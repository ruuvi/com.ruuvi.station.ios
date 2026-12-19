# Current-cloud progressive history

The iOS feature branch now uses the existing **GET /get** API for extended graph
history. No server aggregation route is required. The existing GET contract must
propagate read failures instead of returning an empty successful page; the small
`cloud_main` fix is described below. The
Defaults switch is named **Enable longer history**; its existing stored preference
key is retained and it still defaults to off. The native backend is not selected
by this feature. The final Defaults switch, **Use preset history durations**, defaults
to on: 1/2/3/6/12 hours, 1/2/3/10 days, 1/2 weeks, 1/3/6 months, and 1/2/3 years.
These rolling windows use 7/14, 30/90/180 and 365/730/1096 days respectively;
options beyond the sensor's history allowance are omitted. Disabling the switch
keeps the hour options and lists every whole day through the allowance. Both modes
retain All and the existing custom-date picker. Changing the switch does not
change the selected range or history cache. Week/month/year labels reuse the
shared Web Station translations, now exposed to iOS in the localization submodule.

## Loading and interaction

The selected time range and empty axes appear immediately. Cached history is
shown first; new pages extend the plots while the existing Sync control shows
Downloading (X%). Unloaded gaps have separate datasets, so they
are not joined by a line or fill. Statistics retain dimmed prior values while a window changes, then show dimmed
partial raw-reading statistics until coverage is complete. An empty response is valid coverage of an empty
period; a network error never counts as successful empty history. Zoom detail also
appears page by page and remains visible if a later page fails. Active gestures
still defer chart replacement until the interaction ends.

Requests use `limit=1500`, `sort=desc`, and explicit `mode=sparse` or `mode=dense`.
Recent dense history is requested first, followed by older sparse history. Cached
overlaps prefer the newer fetch, with dense mode only breaking equal-time ties;
an authoritative empty refresh also replaces older readings in that interval. The
24-hour boundary is fixed for each stream. Separate modes avoid the current
mixed-mode API's pagination hole. The next upper bound is the oldest returned
whole-second timestamp minus one. A short page does **not** end pagination:
requests continue until the requested lower bound or an empty page. Every page
is checked for sensor identity, row count, time bounds, strict descending order,
and bounded advertisement payloads.

BLE decoding, calibrated measurement conversion, file I/O and incremental
summaries run in a detached background task. The existing measurement resolver
is used, including derived humidity, AQI, counters and unavailable values. The
chart receives at most 400 actual readings per metric, preserving endpoints,
extrema and raw gap classification. These are not averaged buckets. Min/max and
the time-weighted trapezoidal average are computed from all eligible readings,
including the old average's behavior across genuine gaps. The chart never creates
100,000 DGCharts entries. At most one pending display snapshot
is buffered. The existing DGCharts fork and dataset factory retain line/fill,
markers, alert shading, gap stems/dots and draw-dot preferences. The attributed
`RuuviRawLineChartRenderer` adapter preserves the pinned fork's linear drawing
implementation (revision `1812cfae6612c9d771c3c0d2ead799aadb0ededc`), changing gap
classification to use raw-reading segments. Display sampling alone must not
introduce false gaps. No package pin or shared fork checkout was changed.

An active gesture pauses backfill. A settled zoom or pan prioritizes that visible
window after the existing 200 ms debounce. It uses cached raw pages when present
and requests only missing coverage otherwise. Returning to a completed overview
reuses the retained plot, including after raw cache eviction. A clamped or Y-only
gesture does not reload an unchanged, completed detail window. An unfinished
overview resumes backfill from cached coverage. Explicit and scheduled refreshes
remain separate from gesture completion. Cancelled streams cannot clear a newer
load or schedule its refresh. Updates preserve X transforms and explicit Y zoom;
unzoomed Y bounds expand as older extrema become available. Explicit Sync and
successful Bluetooth sync replay the visible window from the archive plus current local rows, fetching only missing cloud coverage. A sync
completed during a gesture waits for that gesture to finish and preserves zoom.
Passive metadata notifications retain the unchanged-query fast path.
Closing/backgrounding cancels requests and timers. Obsolete tasks cannot publish, and session changes
or lost access clear displayed history. Historical detail is not polled every
minute. Completed views refresh only after the last successful sync while visible and honor
rate-limit retry delays. A custom date picker is bounded by the sensor's plan.

Each raw GET page now has bounded recovery for HTTP 408/429/500/502/503/504 and
transient connection failures. It retries the same cursor at most five times
(six attempts total), using exponential backoff with jitter and numeric or HTTP-date
`Retry-After` values. Successful pages are not downloaded again. Only after HTTP 429 is spacing between subsequent pages retained and gradually
reduced. Ordinary recovered server/network errors do not delay successful pages.
Backoff is cancellable when the user changes range, leaves, or backgrounds the app.
The partial plot and loading progress stay visible throughout recovery; only an
exhausted retry budget or a nonretryable failure reaches the error presenter.
Authorization failures and malformed responses are never retried. Long server
retry windows are deferred to the UI scheduler; pathological values over a day
are not automatically retried.

## Persistent graph history

`CloudHistoryPageCache` now stores raw advertisements and optional prepared values
under backup-excluded Application Support (`RuuviGraphHistory-v4`), with a separate
index for each session/server scope and sensor. The name remains for API compatibility;
these are persistent archives, not an OS-purgeable 128 MiB cache. Production has no
shared byte budget that can evict another sensor's downloaded history. Only eight
indexes stay in memory; leaving that metadata cache does not delete files.

Opening, switching sensors, changing calibration and exporting reuse stored coverage
and request only missing intervals. There is no automatic 48-hour revalidation on
opening. Dense readings stay reusable when they age beyond the current 24-hour
request split. Empty successful pages preserve known-empty coverage. Explicit recent
revalidation remains an internal option; ordinary navigation does not invoke it.

Each file holds at most 1,500 raw readings. Small touching delta pages are compacted
without bridging gaps; overlapping replacements preserve the surrounding history.
Prepared values are retained only when decoder revisions agree. Writes commit new
pages and their atomic index before deleting replaced files. A missing or corrupt
page loses only its own coverage; an unreadable index reports an error and leaves
archive files intact. Export refreshes its page references after compaction.

Existing v3 pages and coverage migrate on first use, off the main thread, without
changing the local measurement database or login. The old disposable copy stays
available for interrupted migration recovery. Previously evicted history needs one
new download; migration cannot recover files that were already discarded.

The Sync control says Downloading only while fetching network gaps, with progress
relative to those gaps. Reading local files and rebuilding a graph do not start a
cloud-download progress cycle. Account/session/server partitions and access checks
remain in force; every page request (including prefetch and export) checks its
captured scope before requesting and again before returning data to the archive.
Tokens never appear in archive paths or payloads.

Each sensor's `maxHistoryDays` limits cloud durations, including owner allowances
for shared sensors, up to 1,096 days. Local sensors show at most ten days. Free
accounts keep the existing locally collected Bluetooth history and local controls;
a zero cloud allowance does not grant cloud history. The default graph duration
is ten days instead of All, preserving explicitly saved selections.

Local measurement storage and the persistent raw/prepared archive follow the
sensor owner's retention: ten days for local sensors and Free local history,
the server-provided number of days for cloud sensors. A missing/unknown cloud
allowance skips deletion until known. The storage policy is independent of the
selected graph duration and is not capped to the graph's 1,096-day UI limit.
Pruning runs opportunistically on foregrounding (at most hourly) and through the
OS background scheduler. SQL deletes use bounded 5,000-row transactions off the
main thread, recheck the current plan inside each transaction, and match complete
MAC/LUID identities. Archive sensor keys use canonical uppercase MAC addresses.
Archive pruning checks the current allowance again when publishing each replacement index, serialized
with sensor plan writes by a SQLite writer transaction. An intervening upgrade,
unknown plan or removed sensor prevents that commit; unpublished replacement
files are discarded and the original archive remains intact. Page preparation
and obsolete-file cleanup stay outside the transaction. Preview files are also
decoded, trimmed and staged before taking the writer lock; authorization only
publishes those files and their prepared in-memory replacements. Partial cache pages retain
aligned readings/prepared values and valid coverage. The latest-value table stays intact. Archives are retained across navigation and app restart. Server retention and authorization still apply.

The hostless `RuuviHistoryRetentionTests` simulator suite passed six tests on
2026-11-26: local/Free/owner/unknown policies, default versus saved settings,
cache trimming across sessions, exact sensor identity, cutoff boundaries, bounded
SQL batches and plan changes. Tests use synthetic SQLite records and cache files;
they do not launch the signed-in app.

## Cloud download feedback

Cloud history uses the existing toolbar Sync control: **Downloading (X%)** while
loading, then **Sync**. The separate progress bar is removed. The toolbar and
scroll-view constraints do not change with progress, and the sync title shrinks
within its available width instead of pushing the duration selector. Bluetooth
sync keeps its existing point-count/cancel overlay and takes display priority.
The underlying cloud title remains current and is restored when Bluetooth ends.
Shared localization provides `TagCharts.Sync.downloading` with the matching
Android identifier `history_downloading_progress` in all six languages.

`RuuviGraphSyncControlTests` runs the production UIKit button without launching the
signed-in app. Both tests pass, covering idle/download/completion/invalid progress
and unchanged graph, duration and sync-slot bounds at widths 320, 390 and 844.

## Local readings and complete exports

Graphs and exports use the same descending merge: cloud wins equal whole-second
timestamps; local-only seconds remain. Local SQLite reads use 1,500-row keyset
pages ordered by `(date, rowid)`. Each indexed MAC/LUID lane reads at most one
page before the combined result is deduplicated and limited again. Matching both
identities therefore neither duplicates a record nor repeatedly scans older rows. An explicit additive migration
installs `(mac, date)` and `(luid, date)` indexes. Migration failure preserves the
database instead of deleting measurements to retry the migration.

CSV/XLSX export traverses the entire selected timeline, not the zoomed plot or its
400 display points. It reads raw cached pages, downloads holes and merges local pages using the same tie rule. Errors abort the
export rather than publishing a partial file. Calibration is applied once.

The writer holds bounded pages instead of one array containing all history. CSV
uses incremental file writes. XLSX uses libxlsxwriter's constant-memory mode and
starts another worksheet at Excel's 1,048,576-row limit, repeating the header.
Cancelling, leaving the graph, changing sensor/allowance, or backgrounding cancels
the export and removes its partial output. The share sheet opens only after the
file has been closed successfully. The screen stays awake during the foreground
export, with its previous idle-timer setting restored afterward. Rows are newest first.

### Full three-year export benchmark, 2026-11-25

An opt-in simulator test supplied **1,578,241 synthetic minute readings** (1,096
days plus both endpoints) to the actual CSV and XLSX service. No signed-in account
or private measurement was accessed. This measures local file generation, not
network download time or physical-device performance.

| Debug iOS 18.6 simulator | CSV | XLSX |
| --- | ---: | ---: |
| File generation | 113.1 s | 129.0 s |
| Output bytes | 222,047,908 | 108,600,896 |
| Peak measured resident growth, including close | 14,450,688 bytes | 3,162,112 bytes |
| Data rows | 1,578,241 | 1,578,241 |

Independent streaming XML verification found two valid XLSX worksheets with
1,048,576 and 529,667 rows including headers. A separate streaming pass verified
every timestamp and temperature in both files, with no missing, repeated or
reordered records. The app never constructs a complete
workbook in memory. The writer drains temporary Foundation objects per page;
the test caller supplies no autorelease pool. File generation at this size remains a multi-minute operation
in Debug; these are measured results, not a sub-second export claim.

The opt-in test is `HistoryExportTests.testFullThreeYearCSVAndXLSXExport` with
`RUUVI_FULL_HISTORY_EXPORT_TEST=1`. It retains synthetic files temporarily for
host-side streaming validation. Routine tests also cover cancellation, exact
short-page continuation, raw rows beyond the plot budget, recent refresh,
missing-file recovery, local/cloud ties, and indexed local pagination.

### Final current-cloud validation, 2026-11-25

The client suite passed 59 tests. The app suite passed 15 tests with four opt-in
tests skipped, including 64 old/new renderer pixel comparisons. The full export
stress test above and both synthetic live GET tests were separately enabled and
passed. Local SQLite tests cover 3,007 rows, equal timestamps, overlapping sensor
identities, keyset page limits and repeated additive migration without data loss.

The final live Test run checked every eligible timestamp in 104,735 synthetic
readings across 72 successful pages. Two transient HTTP 500 errors recovered;
the corresponding narrow CloudWatch check found two throughput-exceeded errors.
No read-capacity settings were changed for this run.

| Debug iOS 18.6 simulator phase | Measured time |
| --- | ---: |
| First visible points on cold load | 896 ms |
| Complete cold download, decode, cache and progressive draws | 93.6 s |
| HTTP sum | 30.4 s |
| BLE decode and calibration | 5.8 s |
| Cached overview, without HTTP or BLE decode | 1.60 s |
| Cached two-day prepare / redraw | 16 / 28 ms |
| Cached hour prepare / redraw | 13 / 25 ms |
| Cached adjacent-hour prepare / redraw | 10 / 25 ms |
| Complete cached raw CSV, 104,735 rows | 13.4 s |

The largest progressive model/layout/draw update was 36.6 ms. The 500 ms warm
overview goal is not yet met. These are Debug simulator measurements, not device
FPS guarantees or a latency distribution. Physical-device testing of the Alpha
build remains necessary. The 1.58-million-row export test measures the writer;
it does not claim that a network download of that size finishes in two minutes.

### Device-test build

The updated November 26 build is
`Build/Ruuvi-Current-Cloud-Long-History-2026112602.ipa`, version 3.10.0,
build **2026112602** in the app and all three extensions. It includes the
`enable longer history` label, aligned progress indicator and zoom-limit request
fix. Fastlane ad hoc export and deep signature/profile verification passed with
the same 28-device profiles. Size: 60,208,560 bytes. SHA-256:
`5e4d19f6b8b4c2a2b03d937e946f0246ab688410a67f0f25b46a518d6611adb4`.
The previous build below is retained separately.

Fastlane produced `Build/Ruuvi-Current-Cloud-Long-History-20261125.ipa`, version
3.10.0, build 2026112501, Alpha configuration. The 60,208,052-byte IPA passed deep
signature verification. Its app and three extensions embed the selected November
18 ad hoc profiles, each with 28 provisioned devices. SHA-256:
`95a1ecc832d5e0bc18da068385789b53aab8c6d37589760eca04f69023671df5`.

Enable **Use dev server** and **Enable longer history** in Defaults for
the Test backend run. The latter remains at the bottom of the list. Automatic
symbol upload was disabled only in the generated project for this local archive;
the original project was restored byte-for-byte afterward. No distribution
upload, Git commit or push was performed. The Test environment reservation was
released after the live checks.

### Test GET failure propagation

`cloud_main`, branch `fix/get-history-error-propagation`, rethrows the existing
`getSensorDataThroughView` catch. The HTTP wrapper then returns an error instead
of pretending that unread measurements do not exist. The sensor-view and GET
handler suites passed 58 + 11 tests, ESLint passed, and SonarJS measured the changed
history function at 9 and input constructor at 11 (limit 15). Inclusive
single-second pages remain readable. Valid intervals made empty by advancing
retention/deletion bounds still return an empty result without a database read;
invalid caller ranges remain errors. IDE MCP inspections were unavailable. The strict project
TypeScript check still reports pre-existing errors in `dataFormat_e0.ts`,
`setAlert.ts`, and `setSensorSetting.ts`; none is in the changed helper.

The Test `/get` Lambda was updated with a revision guard, preserving every deployed
file except the helper's TypeScript and JavaScript. Source SHA-256:
`4bae1fd5591526fa39ceff91d2d12492702980c87a66a2becfce398659885ec7`.
Artifact SHA-256:
`5f27cf7d02fa144d4942f712254421f244f57db144e0b84cfb30022075bce9cb`.
No production deployment, Git commit or push was performed.

## Earlier paginated-path validation (before the November 25 sampling/export changes)

The client suite covers 105,217 synthetic historical readings, short pages,
complete coverage, overlapping windows, prepared-cache reuse, account isolation,
eviction, request validation and cancellation. The app suite covers immediate
empty axes, progressive updates, preserved zoom, unloaded gaps and existing
pixel-level style comparisons. The client suite passed **50 tests** on 2026-11-21. The graph suite passed
**11 tests**, with two opt-in live tests skipped during the offline run; the new
paginated live test was separately enabled and passed. Existing pixel comparisons
cover 32 plot combinations. No production customer data is used.

The deployed Test validation used the dedicated synthetic sensor with three years
of 15-minute history and the recent minute-resolution day. Every eligible timestamp
was checked, not merely the oldest/newest dates or result count. The moving dense
and retention windows made **106,492 readings** eligible during this run.

| Debug iOS 18.6 simulator phase | Measured time |
| --- | ---: |
| First visible points on cold load | 2,077.7 ms |
| Complete cold download, preparation, page caching and progressive draws | 27,611.0 ms |
| HTTP across 74 GET calls | 19,950.2 ms |
| BLE decoding and calibrated value conversion | 5,863.7 ms |
| Cached overview, including redraws, without HTTP or repeated BLE decoding | 1,358.1 ms |
| Cached two-day read / three-chart redraw | 11.9 / 58.4 ms |
| Cached old-hour read / three-chart redraw | 9.6 / 55.1 ms |
| Cached adjacent-hour read / three-chart redraw | 9.8 / 52.5 ms |

There were 73 progressive display updates; the largest measured model/layout/
offscreen draw was 63.1 ms. These are Debug simulator timings, not Release-device
FPS or physical pinch/pan measurements. One cold run is not a latency distribution.
Compared with the earlier 5,000-row prototype, smaller 1,500-row pages increased
HTTP calls but eliminated the general record import that had taken 48.8 seconds;
that prototype took 65.7 seconds overall. The page-size/network runs occurred at
different times and are not a randomized A/B test.

Test read capacity temporarily matched the earlier benchmark (historical 1,000
RCU, dense 100 RCU; writes unchanged at 5 WCU each). Both tables were restored and
verified ACTIVE at their original **5 RCU / 5 WCU** afterward. These numbers do not
measure throughput at the original Test capacity or production concurrency. No
backend code was changed or deployed. The ephemeral live credential copy was
removed, and only synthetic numeric timing/count diagnostics were retained.

### Recovery at unchanged Test capacity (2026-11-21)

The user reported a partial graph followed by the generic history error. A direct
reproduction returned HTTP 500 / `ER_INTERNAL` on the seventh sparse GET. The
backend logs identify the `sensorView` history-read catch, which discards the
original exception. CloudWatch also recorded read-throttle events on the historical
table during this period. This is evidence of capacity pressure, but does not prove
that every masked 500 has that cause.

The previous success at raised capacity missed this failure mode. The iOS page
loader now handles it as described above. Both Test tables stayed ACTIVE at their
original **5 RCU / 5 WCU** throughout the new test; they were verified again at the
end. No server code or capacity was changed. Only the dedicated synthetic fixture
was requested.

The final live test passed with exact timestamp coverage of **105,345 eligible
readings**, **74 successful pages**, and **two HTTP 500s recovered automatically**.
The smaller eligible count than the earlier run reflects the moving recent-data
window and the static fixture. The test reserves a one-hour margin at the oldest
subscription boundary so that retention cannot expire expected rows during a slow
run.

| Debug simulator phase, unchanged Test capacity | Measured time |
| --- | ---: |
| First visible points | 641.4 ms |
| Complete progressive cold load, including retry waits | 84,922.4 ms |
| HTTP, including failed attempts | 21,893.8 ms |
| BLE/value preparation | 5,828.8 ms |
| Cached reopen, including one rolling-boundary refresh request | 1,460.5 ms |
| Cached two-day read / three-chart redraw | 11.6 / 58.4 ms |
| Cached hour read / redraw | 9.8 / 54.5 ms |
| Cached adjacent-hour read / redraw | 9.7 / 55.0 ms |

The maximum progressive model/layout/offscreen draw was 72.7 ms. These remain
single-client Debug simulator timings, not sustained production throughput or
physical-device gesture FPS. A slow table is now recoverable; retries do not make
it faster or reduce the raw DynamoDB read volume.

The initial normal-capacity run completed the cold load in 86.8 seconds but exposed
a test-clock error during cached reopen: it reused the start time, treating pages
saved more than a minute later as future cache entries. The test now uses actual
reopen time and checks the moving sparse/dense boundary. The rerun passed cold,
cached, and all detail phases. Offline validation passed 50 client tests and 11
app/graph tests (two opt-in live cases skipped), including transient failure after
partial display, exact cursor retry, no duplicate counts, cancellation, permanent
error rejection, finite retry budgets, HTTP-date Retry-After and existing plot
style comparisons. The updated build was installed on the existing user simulator;
its extended-history preference and cached pages were retained. Private temporary
live configuration and downloaded error records were removed afterward.

The opt-in test is `PaginatedHistoryLiveTests.testLiveThreeYearGetProgressCacheAndLocalZoom`.
It requires `RUUVI_PAGED_HISTORY_LIVE_CONFIG` pointing to a private temporary JSON
file with `base`, `token`, `sensor`, `synthetic: true`, `seedStart`, `seedEnd` and
`denseEnd`. It refuses any endpoint other than Test and skips when absent. Obtain
an exclusive Test reservation and use only the dedicated synthetic fixture; never
commit the configuration.

---

## Historical aggregation prototype and earlier validation

The following records the earlier server-aggregation implementation and its
validation. It is retained as historical evidence; the feature path described
above has replaced it with paginated GET requests.

Implemented on `feature/cloud-history-aggregation`, based on `origin/main`
`c4a3484f54ed1f3bdf8805463433ec8d94fa2268`. This uses the existing current-cloud
account and API base URL. It does not select the native Go backend.

## Enablement and backend dependency

The **Current cloud aggregated history** switch is the last item in Defaults.
It defaults to off until the matching `POST /history/graph` implementation from
`cloud_main`'s `feature/long-history-aggregation` branch has been deployed to the
chosen cloud environment. The deployed Test endpoint was exercised during the
2026-11-20 validation below; that run did not change or redeploy the backend.
An unavailable endpoint produces an explicit error; it does not start an
unbounded raw-history download.

The iOS branch requires the backend additions for `absoluteHumidity`, `dewPoint`
and `aqi`, not just the initial graph endpoint. The backend calculates these per
reading before aggregation. Derived humidity matches the existing full-card iOS
graph conversion: calibrated RH and unadjusted temperature. Temperature graphs
apply their own offset. Calibration is included in derived-humidity cache keys.
VOC/NOx warm-up zeroes and zero battery readings are omitted as on main.

## Subscription and storage behavior

Each sensor's `maxHistoryDays` drives its available durations. Shared sensors use
the owner's server-provided allowance. No plan names or account-wide entitlement
assumptions are encoded. A 1095-day allowance permits three years; a 731-day
allowance remains 731 days. The endpoint currently caps a request at 1096 days.
Missing/zero allowance does not grant extended cloud access. The server still
checks authorization, retention and deletion boundaries for every request.

The existing local retention/pruning policy, GATT history and measurement-details
popup remain in place. Graph summaries never enter the measurement database and
are never represented as BLE advertisements. CSV/XLSX export continues to export
stored local measurements; a long cloud graph is not a complete raw-history
export or a new raw-data export endpoint.

## Request and rendering path

`RuuviCloudCanonicalProxy` → `RuuviCloudPure` → `RuuviCloudApiURLSession` sends the
existing authorization header to `POST /history/graph`. Only displayed metrics
are requested. Compact columns are preferred; both point and column responses
use the same validated model. Tokens and history are not logged by this transport.
Responses from a replaced account are rejected; cancelling a graph task cancels
its URLSession request. A response larger than 4 MiB is rejected before JSON
expansion. Shape, alignment, ordering, metric, sensor and time bounds are checked.

`CloudGraphLoader` retains one overview and one detail response, each capped at
1500 buckets. All visible plots share the same request. Zoom/pan requests settle
for 200 ms; active gestures defer replacement. New pans cancel obsolete work, and
request identities reject out-of-order responses. Detail replaces intersecting
coarse buckets rather than double-counting them. Overview bounds and zoom matrices
remain stable during detail replacement. Independent Y scales are preserved.

Recent views can refresh every minute while visible. Historical zoom windows
are refreshed when visited, rather than polled continuously. Server retry delays
are observed; 413 size failures and unavailable/malformed endpoints do not enter
an automatic retry loop. Backgrounding or closing the graph cancels its tasks
and timer. Losing authorization discards its retained cloud data.

The existing DGCharts fork and shared dataset factory render the plots: line,
fill, gap stems/dots, dashed hints, markers, alert shading and dot preferences.
Min/max/count-weighted mean use server statistics; counter plots use `last`.
Long axes use bounded tick counts and include years when needed. The indirect
pinch crash guard is included. Bluetooth-state notifications no longer refresh
and re-emit themselves, while the existing permission-alert checks still run.

## Validation

Run from the iOS repository after generating `Ruuvi.xcodeproj`:

```sh
.tools/xcodegen/bin/xcodegen --spec project.yml
xcodebuild -project Ruuvi.xcodeproj -scheme RuuviCloudAlertTests \
  -destination 'platform=iOS Simulator,id=YOUR_TEST_SIMULATOR' test
xcodebuild -project Ruuvi.xcodeproj -scheme station.graphTests \
  -destination 'platform=iOS Simulator,id=YOUR_TEST_SIMULATOR' test
```

The graph suite includes a synthetic fixture emitted by the real backend
accumulator, checked against the pinned iOS Humidity implementation. Other checks
cover compact/point equivalence, malformed replies, subscription bounds, current
cloud authorization, cancellation, account changes, out-of-order results,
three-year overview/detail/pan/short-window browsing, axis density, preserved
zoom, selected metrics and 32 pixel-identical plot comparisons with main's style.
Unit fixtures use synthetic readings and credentials. The opt-in live test uses
a private authorized Test session and a dedicated synthetic sensor.

Initial offline simulator measurements for constructing, laying out and drawing three
plots were about 67 ms for the overview and 60–62 ms for detail replacement;
the one-hour case took about 21 ms. These are Debug simulator timings, include
offscreen image drawing, and exclude server/network latency. They are not device
frame-rate or deployed-cloud performance guarantees.

Live validation against the deployed Test endpoint was completed on 2026-11-20
using a dedicated synthetic sensor and an authorized development session. Real
account measurements were not used. The initial clean iOS 27.2 and iOS 18.6 boots
exceeded Xcode's boot timeout; tests use existing isolated iOS 18.6 simulators.

Earlier local backend companion checks for the iOS additions: 44 focused tests passed,
ESLint and Prettier passed, and changed-function cognitive complexity was at
most 14 (limit 15). The repository-wide TypeScript check still reports the same
20 existing diagnostics in unrelated files. JetBrains inspection tools were not
connected, so IDE inspection was unavailable. Those local checks did not exercise
live DynamoDB or Redis; the later deployed Test validation is recorded below.

A cold three-year request can still exceed the backend's bounded read budget
and return 413. The app displays the request to choose a shorter duration; it
does not split it into many concurrent unbounded reads. Deployment validation
must measure real plan resolutions, cold reads, cache reuse and zoom latency.

Initial offline app-hosted simulator result: all 8 tests passed, including 32 pixel-equal
plot combinations, three-year overview/zoom/pan/one-hour browsing, preserved
zoom matrices, bounded axis labels, obsolete-response cancellation, historical
refresh suppression, Retry-After handling and authorization revocation. The
current-cloud contract/client suite passed 35 tests. Restarting only the
disposable test simulator resolved an installer/debugger stall. The user's
signed-in simulators were not used for those offline tests. The later live UI
validation used the signed-in simulator with the dedicated synthetic sensor.

## Live Test validation (2026-11-20)

The signed-in app's actual double-tap zooms requested and displayed progressively
finer responses. A three-year overview contained 1096 daily buckets. Successive
zooms reduced the interval from one day to hours and minutes without moving the
original timeline. Obsolete responses were discarded during rapid repeated zoom.

The opt-in `testLiveTestBackendOverviewZoomPanAndRecentDetail` also runs the
production `CloudGraphTransport`, `CloudGraphLoader`, adapter and three-chart
controller against Test. Its window changes are programmatic, not physical
pinch/pan gestures. Latest measured results (Debug, iOS 18.6 simulator):

| Window | Download + decode | Model/layout/offscreen draw | Resolution | Buckets |
| --- | ---: | ---: | ---: | ---: |
| Three years | 786 ms | 91 ms | 86400 s | 1096 |
| Two days around two years ago | 192 ms | 76 ms | 180 s | 193 |
| One historical hour | 137 ms | 62 ms | 60 s | 5 |
| Adjacent historical hour | 213 ms | 66 ms | 60 s | 5 |
| One recent hour | 145 ms | 60 ms | 60 s | 61 |

Detail requests additionally wait for the 200 ms gesture debounce. These numbers
are not production-capacity or physical-device frame-rate measurements. The fixture
has a 12-hour baseline, a seven-day 15-minute segment, a separate two-day historical
15-minute segment and a recent one-minute day. Most old windows therefore cannot
reveal more than two readings per day. It is deliberately smaller than three years
of continuous 15-minute production history.

The normal graph suite passed nine tests, including 32 pixel-identical style
combinations, plus the separately enabled live test. The additional pan regression
checks a zero-touch coalesced gesture's accumulated and final translation, viewport
notification, and isolation from ordinary touch panning. The app accepts indirect
scroll input, and its tutorial single tap waits for double-tap zoom to fail.

Device Hub automation currently delivers mouse drags with zero touches **and zero
translation**, and no useful wheel translation. This prevents physical pan
verification through that automation even after fixing the chart's zero-touch
handling. Double-tap zoom is verified through the visible UI; physical pinch and
mouse-pan verification remain outstanding. Do not report the programmatic window
checks as physical-gesture end-to-end tests.

For opt-in live runs, provide `RUUVI_GRAPH_LIVE_CONFIG` to the test host with the
path of a private temporary JSON file containing `base`, `token`, `sensor`,
`synthetic: true` and the synthetic fixture's Unix-seconds anchor `now`. The test
refuses any base except `https://testnet.ruuvi.com` and skips if no config is given.
An exclusive Test reservation and authorized synthetic fixture are required.
Never commit or log the config. Remove it after the run.

Launch a Debug app with `-RuuviGraphDiagnostics` for numeric-only request, bucket,
resolution, gesture and rendering events in subsystem
`com.ruuvi.station.graph.diagnostics`. No account/sensor identifiers, absolute
measurement timestamps, values, tokens or response bodies are recorded. Release
builds do not emit these diagnostic events.

## Download pipeline and live refresh, 2026-11-27

One-page prefetch overlaps the next HTTP request with decoding, local merging and
atomic cache writes. There is one active request and at most one prefetched page;
structured cancellation joins/cancels the outstanding request. Ordinary recovered
server errors no longer retain per-page pacing; explicit throttling still does.

Automatic refresh requests only timestamps after the last successful window, not
archive cache holes. Unchanged sensor updates do not restart the initial load.
Cached dense readings remain reusable across the moving 24-hour split; new requests
use the current split. The graph stays displayed during refresh. If raw archive
pages were evicted, bounded retained plot samples preserve context beside the new
tail; statistics remain dimmed until the underlying range is available.
Those samples are never used to calculate an average. Selecting an uncached range
or exporting can still load missing raw pages. The persistent-archive follow-up below
replaces the earlier opening freshness and eviction policies.

The existing statistics row retains dimmed values during gestures, shows dimmed
raw partial statistics as pages arrive, and restores normal styling with complete
coverage. No status words or extra row appear. Empty completed windows clear prior
values; failed updates keep values dimmed; fallback values are scoped to a sensor.
Live latest-value updates cannot reset the pending statistics label. The temporary
statistics status strings were removed from both apps and shared localization.

The hostless tests exercise the actual loader, label and raw pipeline without
starting the signed-in app. Five synthetic pages with 100 ms HTTP and 100 ms
processing completed in approximately 0.64 seconds versus a 1-second serial work
budget; counters verify the one-request/one-prefetch bound. This is not a production
network benchmark. Refresh tests advance three successful windows with a zero-byte
cache and require every new query to start after the previous sync boundary.

The final focused checks passed 31 cloud pagination/export/retry/statistics/viewport
tests and four hostless loader/label/control tests. The loader check also republishes
unchanged sensor metadata and verifies that no request or download state starts.
The presenter leaves loading state to actual loader progress, including a no-op start.
No signed-in app, private sensor payload or production API was accessed for this run.
The final `station.graphTests build-for-testing` also succeeded. Xcode exited during
build-description setup on one attempt; its retry compiled the final source successfully.

### Navigation persistence follow-up, 2026-11-27

The automatic-refresh fix alone did not address navigation: a fresh graph previously
revalidated 48 hours, and a shared disposable cache could evict another sensor's
archive. The persistent store described above replaces both behaviors. Synthetic
regressions exercise two fully populated three-year windows, A/B/A navigation, a
fresh loader/store instance, a two-day advance across the dense/sparse boundary,
missing-file repair, raw export, twelve isolated sensor indexes, compaction and v3
migration. No private account or production endpoint is used by those checks.

Final follow-up validation: 38 client/paging/export tests, five hostless
loader/control/label tests and six retention tests passed (49 total). The full
simulator app test build passed. The synthetic loader revisit and process-state
recreation checks made zero HTTP requests; crossing the dense/sparse boundary
fetched only the new tail. These checks exercise the real loader and archive
with synthetic input, not a physical-device or production-network benchmark.

### Immediate graph preview, 2026-11-27

Returning to a previously prepared sensor restores its plotted points and statistics
from a bounded memory cache before raw-page work begins. A small saved preview also
provides the first plot after process restart. Existing installations prepare a
preview on the first completed opening of each sensor/range; no history reset or
redownload is needed to create it. Full raw readings remain in the persistent archive.

Previews keep the existing sampled points, timestamps and gap segments. They are
never inputs to export, exact statistics, zoom-detail reduction, coverage checks or
HTTP cursor decisions. Local replay and missing-tail download refresh the plot in
the background; intermediate reductions cannot replace the complete preview. The
previous statistics stay visible and dimmed until the fresh reduction completes.
No new progress row, status text or chart style is introduced.

The preview identity includes sensor, session/server scope, calibration, metrics and
selected duration or absolute range. Rolling previews clip their drawing points to
the current window. Retention removes expired points/coverage and clears statistics
that included them, retaining the valid drawing instead of forcing a blank reload.
Explicit history removal invalidates the matching preview. Bad or missing previews
fall back to raw history. At most 16 previews remain in memory, with 64 disk files
under a 32 MiB budget and a 2 MiB per-file limit; those limits never evict raw history.

Synthetic tests block raw/local-page processing and assert that the saved drawing
is already available, remains unchanged while blocked, then receives exact updated
statistics. They cover 10 days at one-minute spacing (14,401 readings), three years
at fifteen-minute spacing (105,217 readings), A/B/A navigation, restart, account and
calibration isolation, corruption, bounded preview eviction and retention. Measured
first-plotted-state timings exclude chart rendering and are not device benchmarks.

Validation for this follow-up: 51 tests passed (39 client/history/export, six
hostless loader/control/label, six retention), and the full simulator app test
build passed. The final synthetic run supplied the ten-day preview in 0.17 ms
from memory and 3.41 ms from disk; the three-year memory preview took 0.20 ms.
These are controller-data timings with raw replay deliberately blocked, not
measurements of actual screen paint or a private device/account.


### Signed-in simulator UX verification, 2026-11-27

Verified the installed app on the existing iPhone 18 Pro simulator (iOS 27.2)
using Xcode UI tests with real taps, double taps, pinch and drag gestures. Account
state and stored history were preserved. Temporary private UI-test results and
recordings are removed after extracting anonymous layout and timing results.

Covered one-hour, one-day, two-year and three-year selections; changing duration
while a download is active; horizontal time zoom and panning; zooming out at the
limit; repeated next/previous sensor navigation; portrait/landscape rotation;
custom-date cancellation and application; app restart; graph-size changes; and
CSV/XLSX export to the system share sheet without selecting a sharing destination.
The newly exported CSV was parsed and the XLSX ZIP/XML structure validated. These
checks exercise the available account history, not a continuously populated
three-year fixture. No measurement values, sensor names or identifiers are recorded
here. The statistics remained populated through the observed transitions.

Found and fixed a toolbar layout issue: a custom date interval could squeeze the
Sync control to 72 points, leaving insufficient room for Downloading (100%). The
control now reserves a consistent minimum readable width for its localized idle
and download titles; the date title yields first. The visible custom interval uses
localized short dates, while its accessibility label retains the fuller date
range. Duration and action controls have stable accessibility identifiers. The
installed fixed build measured 128 points for Sync in that same layout, with
unchanged plot heights. No line-rendering or data-selection change is part of this
fix.

All four focused GraphSyncControlTests passed, including a new regression covering
long date titles at 320-, 402- and 844-point widths and every integer download
percentage. The full simulator app build-for-testing passed. One gesture run
recorded 381 chart draw calls: median 1.14 ms, maximum 7.61 ms. These measure only
individual simulator draw calls, not whole-frame latency, network time or physical
device performance. Numeric diagnostics also confirmed that horizontal zoom
reduced the visible time span and published finer detail.

The system share sheet's remote accessibility interface required separate test
runs for the two export formats; a test-runner termination timeout was recovered
with simctl. Both formats reached the share sheet successfully. No app crash report
was found during this run. Original portrait orientation, three-month duration and
graph size were restored, with the account still signed in.


For the transient-grid check, both sensors were first allowed to finish preparing
the selected three-month range. Six subsequent alternating arrow taps passed; a
136-frame local recording found no empty-plot interval or collapsed-grid candidate
using plot-color occupancy, and accessibility snapshots retained normal chart
heights and populated statistics. This is a targeted transient-layout check, not
an exhaustive screenshot comparison. The initial attempt switched away before a
newly selected range finished preparing and showed roughly 0.3-second first-plot
gaps; that is distinct from a completed cached revisit. The recordings were deleted
after extracting anonymous metrics. Existing raw history was reused during the
observed revisit, with a small request for the new tail rather than a full archive
download.


### Ten-day preset and empty periods, 2026-11-27

The preset menu includes **10 days**, between one and two weeks, wherever the sensor
allowance permits it. Ten days remains the default for an unset preference; explicit
saved selections are preserved. Daily mode still includes the same ten-day option.

A successfully completed selected period with no displayable readings uses the
existing shared `empty_chart_message` translation instead of blank graphs and empty
statistics. Loading, failed/incomplete results and a zoomed detail window do not
replace the interactive chart with this full-screen empty state. Populated periods
restore the chart normally. No localization strings were added.
Cloud settings notifications leave the empty/loading state to the loader, so an
unchanged notification that requires no load cannot clear a completed empty message.
Validation: both focused UIKit regressions passed on the separate existing test
simulator (preset selection/allowance and empty/loading/error/populated states).
The app compiled and was installed in place on the signed-in simulator. These
empty-result checks use synthetic data; the reported account-specific sensor was
not located by the automated navigation, so that exact live case is not claimed.


### Statistics before the first readings, 2026-11-27

During the initial history load, a statistics row with no current or retained values
reserves its normal height but draws no placeholder text and exposes no placeholder
to accessibility. The first available statistics appear dimmed; completed statistics
use the normal styling. Previously available values remain visible and dimmed during
updates. The completed-empty-period message remains unchanged. No loading words or
new localization strings are introduced.
Five focused label/toolbar tests and the actual chart-controller regression passed.
They cover fixed layout at narrow/wide sizes, hidden initial accessibility, retained
faded values, sensor changes, the latest-value callback before deferred statistics,
and restoration after real readings. The full simulator app built successfully.


### Detail boundaries and the zoom-out limit, 2026-12-02

The raw-history plot now preserves continuity where the overview meets a refined
detail window. Those are parts of one reading sequence, not separate sensor gaps.
Previously a one-minute window containing one reading could acquire artificial
gaps on both sides and lose its line/fill. Actual gaps and unloaded page coverage
remain separate; context points outside the window do not enter its statistics.
The aggregated-response path retains its separate bucket-boundary semantics.

Returning to a completed overview cancels obsolete detail work, clears the detail's
loading/failure state and restores the normal refresh timer. Zooming out is not a
refresh request. New-tail refreshes and explicit Sync remain available.

Three new viewport cases and the maximum-zoom bitmap comparison failed before the
continuity fix. The pending-detail cancellation test separately reproduced the
stale loading state. A ten-day test drives the real chart controller through a
minute-wide viewport, pans to other cached positions and repeatedly restores the
full viewport; neither the network request count nor cloud download-progress count
increases. The one-reading minute plot matches the existing local-history plot
pixel-for-pixel with alert coloring both enabled and disabled.

Live simulator checks used the existing signed-in iPhone 18 Pro and retained its
account/cache. Only opt-in structural diagnostics were collected: deep refinement
used cached pages, including a one-reading detail completed in approximately 44 ms
with no network pages. No sensor names, identifiers, values or private screenshots
were included in the report or tests. The deterministic fixtures are synthetic.

Final validation: all 73 cloud/cache tests, 17 loader/control tests and 27 graph
app tests passed. Four opt-in live-API/large-export checks were skipped; no separate Test
configuration or full three-year export benchmark was requested for this fix. The simulator app built successfully and was installed
in place on the booted iPhone 18 Pro. `git diff --check` passed; SwiftLint had no
serious violations (existing/style warnings remain). No backend, commit or push was
made in this follow-up.

## Buffered pan and zoom (December 2026)

Timestamp spacing stays fixed during a pan at the same scale. Android now generates
its ticks in local calendar time, including fractional-hour time zones, instead of
shifting a short UTC grid outside the visible range. Both apps size labels against
a stable set of time/date strings and retain at least one label at minute zoom.

The exact visible detail remains separate from drawing context. After visible
history finishes, the app prepares and, where needed, downloads one neighboring
viewport on each side, capped at one day per side and clamped to the selected
history window. At most two context drawings are retained, each limited to 1,200
actual readings per metric. Overview and visible detail retain their 400-point
budgets. These are extrema-preserving drawing samples, not averaged measurements.
Statistics and exports continue to use eligible raw readings for their own range.

During a gesture, only cached neighboring pages are prepared (80 ms coalescing).
Network look-ahead is cancelled immediately when interaction resumes or the
selection changes. Visible requests take priority after the existing 200 ms
settling delay; speculative requests never show an extra Downloading cycle.
A transient prefetch failure is silent and does not mark missing history as loaded;
loss of authorization still clears displayed history. Clear, navigation and
backgrounding cancel this work too. Stored coverage prevents redundant downloads.

Finer prepared data replaces coarser drawing data only where its coverage is
known. Real gaps remain gaps, and the shipped line/fill/dot/alert style is retained.
A context update preserves the current X transform and active gesture's Y scale.
Returning to the full timeline uses the retained overview. History outside the
prepared neighbor range can still need file preparation or a network request;
this does not promise instant data after an arbitrary jump into uncached history.

Validation for this change: 18 viewport/sampling tests and 18 loader/toolbar tests
passed on the existing iOS 18.6 simulator. The existing iPhone 18 Pro simulator
passed 24 hosted graph/style/gesture tests (one live-backend test skipped), including
ten-day and 1,096-day cached timelines at minute zoom, three pans, repeated full
zoom-out without extra requests/progress, vertical-scroll arbitration, unchanged
line/fill styling, and timezone label coverage. Synthetic fixtures exercise the
real cache/decoder/rendering paths; this is not a new live API latency benchmark.
