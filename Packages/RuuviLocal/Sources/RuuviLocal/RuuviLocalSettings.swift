import Foundation
import RuuviOntology

public extension Notification.Name {
    static let TemperatureUnitDidChange = Notification.Name("Settings.TemperatureUnitDidChange")
    static let TemperatureAccuracyDidChange = Notification.Name("Settings.TemperatureAccuracyDidChange")
    static let HumidityUnitDidChange = Notification.Name("Settings.HumidityUnitDidChange")
    static let HumidityAccuracyDidChange = Notification.Name("Settings.HumidityAccuracyDidChange")
    static let MeasurementAccuracyDidChange = Notification.Name("Settings.MeasurementAccuracyDidChange")
    static let PressureUnitDidChange = Notification.Name("Settings.PressureUnitDidChange")
    static let PressureUnitAccuracyChange = Notification.Name("Settings.PressureUnitAccuracyChange")
    static let LanguageDidChange = Notification.Name("LanguageDidChange")
    static let CloudProfileLanguageDidChange = Notification.Name("Settings.CloudProfileLanguageDidChange")
    static let isAdvertisementDaemonOnDidChange = Notification.Name("isAdvertisementDaemonOnDidChange")
    static let DownsampleOnDidChange = Notification.Name("DownsampleOnDidChange")
    static let ChartDurationHourDidChange = Notification.Name("ChartDurationHourDidChange")
    static let ChartDrawDotsOnDidChange = Notification.Name("ChartDrawDotsOnDidChange")
    static let ChartStatsOnDidChange = Notification.Name("ChartStatsOnDidChange")
    static let CloudModeDidChange = Notification.Name("CloudModeDidChange")
    static let SensorCalibrationDidChange = Notification.Name("CalibrationDidChange")
    static let DashboardTypeDidChange = Notification.Name("DashboardTypeDidChange")
    static let DashboardTapActionTypeDidChange = Notification.Name("DashboardTapActionTypeDidChange")
    static let AppearanceSettingsDidChange = Notification.Name("AppearanceSettingsDidChange")
    static let AlertSoundSettingsDidChange = Notification.Name("AlertSoundSettingsDidChange")
    static let EmailAlertSettingsDidChange = Notification.Name("EmailAlertSettingsDidChange")
    static let PushAlertSettingsDidChange = Notification.Name("PushAlertSettingsDidChange")
    static let MarketingPreferenceDidChange = Notification.Name("MarketingPreferenceDidChange")
    static let LimitAlertNotificationsSettingsDidChange =
        Notification.Name("LimitAlertNotificationsSettingsDidChange")
    static let DashboardSensorOrderDidChange = Notification.Name("DashboardSensorOrderDidChange")
    static let WidgetRefreshIntervalDidChange = Notification.Name("WidgetRefreshIntervalDidChange")
}

public enum DashboardTypeKey: String {
    case type
}

public enum DashboardTapActionTypeKey: String {
    case type
}

public enum AppearanceTypeKey: String {
    case style
}

public protocol RuuviLocalSettings: AnyObject {
    var signedInAtleastOnce: Bool { get set }
    /// When syncing for the first time (after sign in) or extensive changes
    /// like cloud sync
    var isSyncing: Bool { get set }
    var syncExtensiveChangesInProgress: Bool { get set }
    /// Blocks cloud sync while signal visibility migration updates the display order.
    /// Temporary workaround until proper sync/local data collision handling is in place.
    var signalVisibilityMigrationInProgress: Bool { get set }
    var temperatureUnit: TemperatureUnit { get set }
    var temperatureAccuracy: MeasurementAccuracyType { get set }
    var humidityUnit: HumidityUnit { get set }
    var humidityAccuracy: MeasurementAccuracyType { get set }
    var relativeHumidityAccuracy: MeasurementAccuracyType { get set }
    var absoluteHumidityAccuracy: MeasurementAccuracyType { get set }
    var dewPointAccuracy: MeasurementAccuracyType { get set }
    var pressureUnit: UnitPressure { get set }
    var pressureAccuracy: MeasurementAccuracyType { get set }
    var pmAccuracy: MeasurementAccuracyType { get set }
    var accelerationAccuracy: MeasurementAccuracyType { get set }
    var voltageAccuracy: MeasurementAccuracyType { get set }
    var welcomeShown: Bool { get set }
    var showGraphLongPressTutorial: Bool { get set }
    var tosAccepted: Bool { get set }
    var analyticsConsentGiven: Bool { get set }
    var tagChartsLandscapeSwipeInstructionWasShown: Bool { get set }
    var language: Language { get set }
    var cloudProfileLanguageCode: String? { get set }
    /// Returns false if the profile language changed while the sync was in flight.
    func setCloudProfileLanguageCode(_ code: String, ifCurrent expected: String?) -> Bool
    var isAdvertisementDaemonOn: Bool { get set }
    var advertisementDaemonIntervalMinutes: Int { get set }
    var connectionTimeout: TimeInterval { get set }
    var serviceTimeout: TimeInterval { get set }
    var cardsSwipeHintWasShown: Bool { get set }
    var alertsMuteIntervalMinutes: Int { get set }
    var movementAlertHysteresisMinutes: Int { get set }
    func movementAlertHysteresisLastEvents() -> [String: Date]
    func setMovementAlertHysteresisLastEvents(_ values: [String: Date])
    var saveHeartbeats: Bool { get set }
    var saveHeartbeatsIntervalMinutes: Int { get set }
    var saveHeartbeatsForegroundIntervalSeconds: Int { get set }
    var webPullIntervalMinutes: Int { get set }
    /// Maximum history window presented by graphs and exports. Does not delete database records.
    var dataPruningOffsetHours: Int { get set }
    var chartIntervalSeconds: Int { get set }
    var chartDurationHours: Int { get set }
    // This is the property that is synced to cloud.
    // However, it is disabled for now because of performance issue on iOS.
    // Once we fix the performance issue, we will enable this property.
    var chartDownsamplingOn: Bool { get set }
    // This is the property to enable/disable downsampling on the device.
    // This property is not synced to cloud.
    var chartShowAllMeasurements: Bool { get set }
    var chartDrawDotsOn: Bool { get set }
    var chartStatsOn: Bool { get set }
    var chartShowAll: Bool { get set }
    var networkPullIntervalSeconds: Int { get set }
    var widgetRefreshIntervalMinutes: Int { get set }
    var forceRefreshWidget: Bool { get set }
    var networkPruningIntervalHours: Int { get set }
    var experimentalFeaturesEnabled: Bool { get set }
    var cloudModeEnabled: Bool { get set }
    var useSimpleWidget: Bool { get set }
    var appIsOnForeground: Bool { get set }
    var appOpenedCount: Int { get set }
    var appOpenedInitialCountToAskReview: Int { get set }
    var appOpenedCountDivisibleToAskReview: Int { get set }
    var appStoreReviewLastRequestAppOpenedCount: Int { get set }
    var dashboardEnabled: Bool { get set }
    var dashboardType: DashboardType { get set }
    var dashboardTapActionType: DashboardTapActionType { get set }
    // For migration of users below version 3.0.0 who might have other
    // dashboard tap action than cards. Default is cards.
    var showFullSensorCardOnDashboardTap: Bool { get set }
    var dashboardSensorOrder: [String] { get set }
    var theme: RuuviTheme { get set }
    var hideNFCForSensorContest: Bool { get set }
    var alertSound: RuuviAlertSound { get set }
    var emailAlertDisabled: Bool { get set }
    var pushAlertDisabled: Bool { get set }
    var marketingPreference: Bool { get set }
    var limitAlertNotificationsEnabled: Bool { get set }
    var showSwitchStatusLabel: Bool { get set }
    var showAlertsRangeInGraph: Bool { get set }
    var useNewGraphRendering: Bool { get set }
    var imageCompressionQuality: Int { get set }
    var chartsPerScreen: Int { get set }

    /// Syncs full history for each sensor when associated charts
    /// is presented. Much efficient.
    var historySyncForEachSensor: Bool { get set }
    var includeDataSourceInHistoryExport: Bool { get set }

    var customTempAlertLowerBound: Double { get set }
    var customTempAlertUpperBound: Double { get set }

    func keepConnectionDialogWasShown(for luid: LocalIdentifier) -> Bool
    func setKeepConnectionDialogWasShown(_ shown: Bool, for luid: LocalIdentifier)

    func firmwareUpdateDialogWasShown(for luid: LocalIdentifier) -> Bool
    func setFirmwareUpdateDialogWasShown(_ shown: Bool, for luid: LocalIdentifier)

    func cardToOpenFromWidget() -> String?
    func setCardToOpenFromWidget(for macId: String?)

    func lastOpenedChart() -> String?
    func setLastOpenedChart(with id: String?)

    func setOwnerCheckDate(for macId: MACIdentifier?, value: Date?)
    func ownerCheckDate(for macId: MACIdentifier?) -> Date?

    func ledBrightnessSelection(for macId: MACIdentifier?) -> RuuviLedBrightnessLevel?
    func setLedBrightnessSelection(_ selection: RuuviLedBrightnessLevel?, for macId: MACIdentifier?)

    func syncDialogHidden(for luid: LocalIdentifier) -> Bool
    func setSyncDialogHidden(_ hidden: Bool, for luid: LocalIdentifier)

    func setNotificationsBadgeCount(value: Int)
    func notificationsBadgeCount() -> Int

    func showCustomTempAlertBound(for id: String) -> Bool
    func setShowCustomTempAlertBound(_ show: Bool, for id: String)
    func showCustomCO2AlertBound(for id: String) -> Bool
    func setShowCustomCO2AlertBound(_ show: Bool, for id: String)
    func showCustomPMAlertBound(for id: String) -> Bool
    func setShowCustomPMAlertBound(_ show: Bool, for id: String)

    func dashboardSignInBannerHidden(for version: String) -> Bool
    func setDashboardSignInBannerHidden(for version: String)

    /// Restores settings owned by the signed-in cloud profile to their app defaults.
    /// Device-only preferences are intentionally left unchanged.
    func resetCloudProfileSettings()
}
