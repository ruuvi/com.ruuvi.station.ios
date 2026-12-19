import Foundation

public protocol RuuviLocalFlags {
    // MARK: Legacy flags
    // TODO: Move legacy feature flags here
    // MARK: End Legacy flags

    /// When enabled show Sensor Card Settings UI with New Settings
    var showNewSettings: Bool { get set }

    /// When enabled downloads beta version instead of stable
    var downloadBetaFirmware: Bool { get set }

    /// When enabled downloads alpha version
    var downloadAlphaFirmware: Bool { get set }

    /// When enabled, nearby local (non-cloud) Ruuvi Air sensors automatically
    /// sync GATT history while the app is in the foreground or when opening graph.
    var autoSyncGattHistoryForRuuviAir: Bool { get set }

    /// Minimum age (in minutes) of the last GATT sync date before
    /// auto GATT sync starts for Ruuvi Air.
    /// `0` means always auto sync.
    var autoSyncGattHistoryForRuuviAirMinimumLastSyncDateAgeMinutes: Int { get set }

    /// When enabled, multiple GATT history sync operations can run
    /// while navigating between sensors in graph.
    var allowConcurrentGattSyncForMultipleSensors: Bool { get set }

    /// Controls visibility of the newsletter card and marketing preference UI.
    var showMarketingPreference: Bool { get set }

    /// Minimum time between marketing consent prompts, in minutes.
    /// Defaults and supported bounds are defined by `RuuviMarketingConsentPromptInterval`.
    var marketingConsentPromptIntervalMinutes: Int { get set }

    /// When enabled, shows a search button on the dashboard that
    /// expands into a search bar to filter sensors by name.
    var showDashboardSensorSearch: Bool { get set }

    /// Age in seconds after which dashboard and sensor card measurements are marked outdated.
    var measurementStaleTimeoutSeconds: Int { get set }

    /// Maximum number of points used for graph downsampling.
    /// Defaults to 3000.
    var graphDownsampleMaximumPoints: Int { get set }

    /// Enables extended history through the current cloud history API.
    var cloudHistoryAggregation: Bool { get set }

    /// Uses the production duration presets instead of listing every history day.
    var useHistoryDurationPresets: Bool { get set }
}

public extension RuuviLocalFlags {
    var useHistoryDurationPresets: Bool {
        get { true }
        set {
            // This fallback has no storage; RuuviLocalFlagsUserDefaults persists changes in the app.
            _ = newValue
        }
    }

    var cloudHistoryAggregation: Bool {
        get { false }
        set {
            // This fallback has no storage; RuuviLocalFlagsUserDefaults persists changes in the app.
            _ = newValue
        }
    }
}
