import Foundation

final class RuuviLocalFlagsUserDefaults: RuuviLocalFlags {

    // MARK: Legacy flags
    // TODO: Move legacy feature flags here
    // MARK: End Legacy flags

    @UserDefault("RuuviFeatureFlags.showNewSettings", defaultValue: false)
    var showNewSettings: Bool

    @UserDefault("RuuviFeatureFlags.downloadBetaFirmware", defaultValue: false)
    var downloadBetaFirmware: Bool

    @UserDefault("RuuviFeatureFlags.downloadAlphaFirmware", defaultValue: false)
    var downloadAlphaFirmware: Bool

    @UserDefault("RuuviFeatureFlags.autoSyncGattHistoryForRuuviAir", defaultValue: true)
    var autoSyncGattHistoryForRuuviAir: Bool

    // Keep the existing storage key to preserve previously saved values.
    @UserDefault("RuuviFeatureFlags.autoSyncGattHistoryForRuuviAirMinimumLastDataAgeMinutes", defaultValue: 5)
    var autoSyncGattHistoryForRuuviAirMinimumLastSyncDateAgeMinutes: Int

    @UserDefault("RuuviFeatureFlags.allowConcurrentGattSyncForMultipleSensors", defaultValue: true)
    var allowConcurrentGattSyncForMultipleSensors: Bool

    @UserDefault("RuuviFeatureFlags.showMarketingPreference", defaultValue: true)
    var showMarketingPreference: Bool

    @UserDefault("RuuviFeatureFlags.marketingConsentPromptIntervalMinutes",
                 defaultValue: RuuviMarketingConsentPromptInterval.defaultMinutes)
    private var storedMarketingConsentPromptIntervalMinutes: Int

    var marketingConsentPromptIntervalMinutes: Int {
        get { RuuviMarketingConsentPromptInterval.normalized(storedMarketingConsentPromptIntervalMinutes) }
        set { storedMarketingConsentPromptIntervalMinutes = RuuviMarketingConsentPromptInterval.normalized(newValue) }
    }

    @UserDefault("RuuviFeatureFlags.showDashboardSensorSearch", defaultValue: false)
    var showDashboardSensorSearch: Bool

    @UserDefault("RuuviFeatureFlags.measurementStaleTimeoutSeconds",
                 defaultValue: RuuviMeasurementFreshness.defaultTimeoutSeconds)
    private var storedMeasurementStaleTimeoutSeconds: Int

    var measurementStaleTimeoutSeconds: Int {
        get { RuuviMeasurementFreshness.normalizedTimeout(storedMeasurementStaleTimeoutSeconds) }
        set { storedMeasurementStaleTimeoutSeconds = RuuviMeasurementFreshness.normalizedTimeout(newValue) }
    }

    @UserDefault("RuuviFeatureFlags.graphDownsampleMaximumPoints", defaultValue: 3000)
    var graphDownsampleMaximumPoints: Int

    @UserDefault("RuuviFeatureFlags.cloudHistoryAggregation", defaultValue: false)
    var cloudHistoryAggregation: Bool

    @UserDefault("RuuviFeatureFlags.useHistoryDurationPresets", defaultValue: true)
    var useHistoryDurationPresets: Bool

}
