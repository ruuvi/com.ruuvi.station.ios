import Foundation
import RuuviLocal
import RuuviLocalization
import RuuviUser
import WidgetKit

// swiftlint:disable file_length

class DefaultsPresenter: NSObject, DefaultsModuleInput {
    weak var view: DefaultsViewInput!
    var router: DefaultsRouterInput!
    var settings: RuuviLocalSettings!
    var flags: RuuviLocalFlags!
    var ruuviUser: RuuviUser!
    var output: DefaultsModuleOutput?

    let appGroupDefaults = UserDefaults(
        suiteName: AppGroupConstants.appGroupSuiteIdentifier
    )

    func configure(output: DefaultsModuleOutput) {
        configureViewModels()
        self.output = output
    }

    func dismiss(completion: (() -> Void)?) {
        router.dismiss()
        completion?()
    }
}

// MARK: - DefaultsViewOutput

extension DefaultsPresenter: DefaultsViewOutput {
    func viewDidTriggerUseDevServer(useDevServer: Bool?) {
        changeRuuviCloudEndpoint(useDevServer: useDevServer)
    }
}

// MARK: Private

extension DefaultsPresenter {
    private func configureViewModels() {
        view.viewModels = [
            buildWelcomeShown(),
            buildTOSAccepted(),
            buildChartsSwipeInstruction(),
            buildGraphLongPressInstruction(),
            buildConnectionTimeout(),
            buildServiceTimeout(),
            buildCardsSwipeHint(),
            buildAlertsMuteInterval(),
            buildWebPullInterval(),
            buildNetworkPullingInterval(),
            buildWidgetRefreshInterval(),
            buildPruningOffsetHours(),
            buildChartIntervalSeconds(),
            buildChartDurationHours(),
            buildGraphDownsampleMaximumPoints(),
            saveAdvertisementsInterval(),
            saveHeartbeatsForgroundInterval(),
            movementAlertHysteresisInterval(),
            buildImageCompressionQuality(),
            buildAskForReviewFirstTime(),
            buildAskForReviewLater(),
            buildDashboardCardTapAction(),
            buildConnectToDevServer(),
            buildHideNFCButtonInSensorContents(),
            buildIsAuthorized(),
            buildAuthToken(),
            buildIsAuthorized(),
            buildShowStatusLabelSettings(),
            buildShowAlertRangeInGraph(),
            buildUseNewChartsRendering(),
            buildDoIndividualHistorySync(),
            buildIncludeDataSourceInHistoryExport(),
            buildShowNewSettings(),
            buildDownloadBetaFirmware(),
            buildDownloadAlphaFirmware(),
            buildAutoSyncGattHistoryForRuuviAir(),
            buildAutoSyncGattHistoryForRuuviAirMinimumLastSyncDateAgeMinutes(),
            buildAllowConcurrentGattSyncForMultipleSensors(),
            buildShowMarketingPreference(),
            buildMarketingConsentPromptInterval(),
            buildShowDashboardSensorSearch(),
            buildMeasurementStaleTimeout(),
            buildCloudHistoryAggregation(),
            buildUseHistoryDurationPresets(),
        ]
    }

    private func buildWelcomeShown() -> DefaultsViewModel {
        let welcomeShown = DefaultsViewModel()
        welcomeShown.title = RuuviLocalization.Defaults.WelcomeShown.title
        welcomeShown.boolean.value = settings.welcomeShown
        welcomeShown.hideStatusLabel.value = !settings.showSwitchStatusLabel
        welcomeShown.type.value = .switcher

        bind(welcomeShown.boolean, fire: false) { observer, welcomeShown in
            observer.settings.welcomeShown = welcomeShown.bound
        }
        return welcomeShown
    }

    private func buildTOSAccepted() -> DefaultsViewModel {
        let welcomeShown = DefaultsViewModel()
        welcomeShown.title = RuuviLocalization.Defaults.TOSAccepted.title
        welcomeShown.boolean.value = settings.tosAccepted
        welcomeShown.hideStatusLabel.value = !settings.showSwitchStatusLabel
        welcomeShown.type.value = .switcher

        bind(welcomeShown.boolean, fire: false) { observer, welcomeShown in
            observer.settings.tosAccepted = welcomeShown.bound
        }
        return welcomeShown
    }

    private func buildChartsSwipeInstruction() -> DefaultsViewModel {
        let tagChartsLandscapeSwipeInstructionWasShown = DefaultsViewModel()
        tagChartsLandscapeSwipeInstructionWasShown.title
            = RuuviLocalization.Defaults.ChartsSwipeInstructionWasShown.title
        tagChartsLandscapeSwipeInstructionWasShown.boolean.value
            = settings.tagChartsLandscapeSwipeInstructionWasShown
        tagChartsLandscapeSwipeInstructionWasShown.hideStatusLabel.value =
                !settings.showSwitchStatusLabel
        tagChartsLandscapeSwipeInstructionWasShown.type.value = .switcher

        bind(tagChartsLandscapeSwipeInstructionWasShown.boolean, fire: false) {
            observer, tagChartsLandscapeSwipeInstructionWasShown in
            observer.settings.tagChartsLandscapeSwipeInstructionWasShown =
                tagChartsLandscapeSwipeInstructionWasShown.bound
        }
        return tagChartsLandscapeSwipeInstructionWasShown
    }

    private func buildGraphLongPressInstruction() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Show graph long press instruction"
        viewModel.boolean.value = settings.showGraphLongPressTutorial
        viewModel.hideStatusLabel.value =
                !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, value in
            observer.settings.showGraphLongPressTutorial = value.bound
        }
        return viewModel
    }

    private func buildConnectionTimeout() -> DefaultsViewModel {
        let connectionTimeout = DefaultsViewModel()
        connectionTimeout.title = RuuviLocalization.Defaults.ConnectionTimeout.title
        connectionTimeout.integer.value = Int(settings.connectionTimeout)
        connectionTimeout.type.value = .stepper
        connectionTimeout.unit = .seconds

        bind(connectionTimeout.integer, fire: false) { observer, connectionTimeout in
            observer.settings.connectionTimeout = TimeInterval(connectionTimeout.bound)
        }
        return connectionTimeout
    }

    private func buildServiceTimeout() -> DefaultsViewModel {
        let serviceTimeout = DefaultsViewModel()
        serviceTimeout.title = RuuviLocalization.Defaults.ServiceTimeout.title
        serviceTimeout.integer.value = Int(settings.serviceTimeout)
        serviceTimeout.type.value = .stepper
        serviceTimeout.unit = .seconds

        bind(serviceTimeout.integer, fire: false) { observer, serviceTimeout in
            observer.settings.serviceTimeout = TimeInterval(serviceTimeout.bound)
        }
        return serviceTimeout
    }

    private func buildCardsSwipeHint() -> DefaultsViewModel {
        let cardsSwipeHint = DefaultsViewModel()
        cardsSwipeHint.title = RuuviLocalization.Defaults.CardsSwipeHint.title
        cardsSwipeHint.boolean.value = settings.cardsSwipeHintWasShown
        cardsSwipeHint.hideStatusLabel.value =
                !settings.showSwitchStatusLabel
        cardsSwipeHint.type.value = .switcher

        bind(cardsSwipeHint.boolean, fire: false) { observer, cardsSwipeHintWasShown in
            observer.settings.cardsSwipeHintWasShown = cardsSwipeHintWasShown.bound
        }
        return cardsSwipeHint
    }

    private func buildAlertsMuteInterval() -> DefaultsViewModel {
        let alertsInterval = DefaultsViewModel()
        alertsInterval.title = RuuviLocalization.Defaults.AlertsMuteInterval.title
        alertsInterval.integer.value = settings.alertsMuteIntervalMinutes
        alertsInterval.unit = .minutes
        alertsInterval.type.value = .stepper

        bind(alertsInterval.integer, fire: false) { observer, alertsInterval in
            observer.settings.alertsMuteIntervalMinutes = alertsInterval.bound
        }
        return alertsInterval
    }

    private func buildWebPullInterval() -> DefaultsViewModel {
        let webPullInterval = DefaultsViewModel()
        webPullInterval.title = RuuviLocalization.Defaults.WebPullInterval.title
        webPullInterval.integer.value = settings.webPullIntervalMinutes
        webPullInterval.unit = .minutes
        webPullInterval.type.value = .stepper

        bind(webPullInterval.integer, fire: false) { observer, webPullInterval in
            observer.settings.webPullIntervalMinutes = webPullInterval.bound
        }
        return webPullInterval
    }

    private func buildNetworkPullingInterval() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.NetworkPullingInterval.title
        viewModel.integer.value = settings.networkPullIntervalSeconds
        viewModel.unit = .seconds
        viewModel.type.value = .stepper

        bind(viewModel.integer, fire: false) { observer, interval in
            observer.settings.networkPullIntervalSeconds = interval.bound
        }
        return viewModel
    }

    private func buildWidgetRefreshInterval() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.WidgetsRefreshInterval.title
        viewModel.integer.value = settings.widgetRefreshIntervalMinutes
        viewModel.unit = .minutes
        viewModel.type.value = .stepper

        bind(viewModel.integer, fire: false) { observer, interval in
            observer.settings.widgetRefreshIntervalMinutes = interval.bound
        }
        return viewModel
    }

    private func buildPruningOffsetHours() -> DefaultsViewModel {
        let pruningOffsetHours = DefaultsViewModel()
        pruningOffsetHours.title = RuuviLocalization.Defaults.PruningOffsetHours.title
        pruningOffsetHours.integer.value = settings.dataPruningOffsetHours
        pruningOffsetHours.unit = .hours
        pruningOffsetHours.type.value = .stepper

        bind(pruningOffsetHours.integer, fire: false) { observer, pruningOffsetHours in
            observer.settings.dataPruningOffsetHours = pruningOffsetHours.bound
        }
        return pruningOffsetHours
    }

    private func buildChartIntervalSeconds() -> DefaultsViewModel {
        let chartIntervalSeconds = DefaultsViewModel()
        chartIntervalSeconds.title = RuuviLocalization.Defaults.ChartIntervalSeconds.title
        chartIntervalSeconds.integer.value = settings.chartIntervalSeconds
        chartIntervalSeconds.unit = .seconds
        chartIntervalSeconds.type.value = .stepper

        bind(chartIntervalSeconds.integer, fire: false) { observer, chartIntervalSeconds in
            observer.settings.chartIntervalSeconds = chartIntervalSeconds.bound
        }
        return chartIntervalSeconds
    }

    private func buildChartDurationHours() -> DefaultsViewModel {
        let chartDurationHours = DefaultsViewModel()
        chartDurationHours.title = RuuviLocalization.Defaults.ChartDurationHours.title
        chartDurationHours.integer.value = settings.chartDurationHours
        chartDurationHours.unit = .hours
        chartDurationHours.type.value = .stepper

        bind(chartDurationHours.integer, fire: false) { observer, chartDurationHours in
            observer.settings.chartDurationHours = chartDurationHours.bound
        }
        return chartDurationHours
    }

    private func buildGraphDownsampleMaximumPoints() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.item.value = .graphDownsampleMaximumPoints
        viewModel.title = "Graph downsample max points"
        viewModel.integer.value = min(5000, max(1000, flags.graphDownsampleMaximumPoints))
        viewModel.unit = .decimal
        viewModel.type.value = .stepper

        bind(viewModel.integer, fire: false) { observer, points in
            observer.flags.graphDownsampleMaximumPoints = min(5000, max(1000, points.bound))
        }
        return viewModel
    }

    private func saveHeartbeatsForgroundInterval() -> DefaultsViewModel {
        let heartbeatsInterval = DefaultsViewModel()
        heartbeatsInterval.title = RuuviLocalization.Defaults.BackgroundScanning.Foreground.interval
        heartbeatsInterval.integer.value = settings.saveHeartbeatsForegroundIntervalSeconds
        heartbeatsInterval.unit = .seconds
        heartbeatsInterval.type.value = .stepper

        bind(heartbeatsInterval.integer, fire: false) { observer, interval in
            observer.settings.saveHeartbeatsForegroundIntervalSeconds = interval.bound
        }
        return heartbeatsInterval
    }

    private func buildImageCompressionQuality() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.item.value = .imageCompressionQuality
        viewModel.title = RuuviLocalization.Defaults.ImageCompressionQuality.title
        viewModel.integer.value = settings.imageCompressionQuality
        viewModel.unit = .decimal
        viewModel.type.value = .stepper

        bind(viewModel.integer, fire: false) { observer, integer in
            observer.settings.imageCompressionQuality = integer.bound
        }
        return viewModel
    }

    private func saveAdvertisementsInterval() -> DefaultsViewModel {
        let advertisementInterval = DefaultsViewModel()
        advertisementInterval.title = RuuviLocalization.ForegroundRow.Advertisement.title
        advertisementInterval.integer.value = settings.advertisementDaemonIntervalMinutes
        advertisementInterval.unit = .minutes
        advertisementInterval.type.value = .stepper

        bind(advertisementInterval.integer, fire: false) { observer, interval in
            observer.settings.advertisementDaemonIntervalMinutes = interval.bound
        }
        return advertisementInterval
    }

    private func movementAlertHysteresisInterval() -> DefaultsViewModel {
        let hysteresisInterval = DefaultsViewModel()
        hysteresisInterval.title = "Movement alert blink hysteresis"
        hysteresisInterval.integer.value = settings.movementAlertHysteresisMinutes
        hysteresisInterval.unit = .minutes
        hysteresisInterval.type.value = .stepper

        bind(hysteresisInterval.integer, fire: false) { observer, interval in
            observer.settings.movementAlertHysteresisMinutes = interval.bound
        }
        return hysteresisInterval
    }

    private func buildAskForReviewFirstTime() -> DefaultsViewModel {
        let askForReviewAtLaunch = DefaultsViewModel()
        askForReviewAtLaunch.title = RuuviLocalization.Defaults.AppLaunchRequiredForReview.Count.title
        askForReviewAtLaunch.integer.value = settings.appOpenedInitialCountToAskReview
        askForReviewAtLaunch.unit = .decimal
        askForReviewAtLaunch.type.value = .stepper

        bind(askForReviewAtLaunch.integer, fire: false) { observer, interval in
            observer.settings.appOpenedInitialCountToAskReview = interval.bound
        }
        return askForReviewAtLaunch
    }

    private func buildAskForReviewLater() -> DefaultsViewModel {
        let askForReviewAtLaunch = DefaultsViewModel()
        askForReviewAtLaunch.title = RuuviLocalization.Defaults.AskReviewIfLaunchDivisibleBy.Count.title
        askForReviewAtLaunch.integer.value = settings.appOpenedCountDivisibleToAskReview
        askForReviewAtLaunch.unit = .decimal
        askForReviewAtLaunch.type.value = .stepper

        bind(askForReviewAtLaunch.integer, fire: false) { observer, interval in
            observer.settings.appOpenedCountDivisibleToAskReview = interval.bound
        }
        return askForReviewAtLaunch
    }

    private func buildIsAuthorized() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.UserAuthorized.title
        viewModel.type.value = .plain
        viewModel.value.value = ruuviUser.isAuthorized ? RuuviLocalization.yes : RuuviLocalization.no
        return viewModel
    }

    private func buildAuthToken() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Auth Token"
        viewModel.type.value = .plain
        viewModel.value.value = ruuviUser.apiKey
        return viewModel
    }

    private func buildDashboardCardTapAction() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.DashboardTapActionChart.title
        viewModel.boolean.value = settings.dashboardTapActionType == .chart
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, showChart in
            if let showChart {
                observer.settings.dashboardTapActionType = showChart ? .chart : .card
            }
        }
        return viewModel
    }

    private func buildConnectToDevServer() -> DefaultsViewModel {
        let useDevServer = appGroupDefaults?.bool(
            forKey: AppGroupConstants.useDevServerKey
        ) ?? false

        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.DevServer.title
        viewModel.boolean.value = useDevServer
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        // This is a different settings than all other local settings.
        // We will store this into the app group prefs so that it can be accessed
        // in the widgets too.
        // This also has to be loaded in the AppAssembly. So, we can't really use
        // local settings module for this since we load the whole Local settings in
        // the AppAssembly.
        bind(
            viewModel.boolean,
            fire: false
        ) { [weak self] _, useDevServer in
            self?.view
                .showEndpointChangeConfirmationDialog(
                    useDevServer: useDevServer
                )
        }
        return viewModel
    }

    private func buildHideNFCButtonInSensorContents() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.HideNFC.title
        viewModel.boolean.value = settings.hideNFCForSensorContest
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(
            viewModel.boolean,
            fire: false
        ) { observer, hideNFC in
            observer.settings.hideNFCForSensorContest = hideNFC.bound
        }
        return viewModel
    }

    private func buildShowStatusLabelSettings() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.ShowStatusLabelSettings.title
        viewModel.boolean.value = settings.showSwitchStatusLabel
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, show in
            observer.settings.showSwitchStatusLabel = GlobalHelpers.getBool(from: show)
        }

        return viewModel
    }

    private func buildShowAlertRangeInGraph() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.ShowAlertRangeInCharts.title
        viewModel.boolean.value = settings.showAlertsRangeInGraph
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, show in
            observer.settings.showAlertsRangeInGraph = GlobalHelpers.getBool(from: show)
        }

        return viewModel
    }

    private func buildUseNewChartsRendering() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.UseNewChart.title
        viewModel.boolean.value = settings.useNewGraphRendering
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, show in
            observer.settings.useNewGraphRendering = GlobalHelpers.getBool(from: show)
        }

        return viewModel
    }

    private func buildDoIndividualHistorySync() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.HistorySyncPerSensor.title
        viewModel.boolean.value = settings.historySyncForEachSensor
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, bool in
            observer.settings.historySyncForEachSensor = GlobalHelpers.getBool(from: bool)
        }

        return viewModel
    }

    private func buildIncludeDataSourceInHistoryExport() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = RuuviLocalization.Defaults.IncludeDataSourceInHistoryExport.title
        viewModel.boolean.value = settings.includeDataSourceInHistoryExport
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, bool in
            observer.settings.includeDataSourceInHistoryExport = GlobalHelpers.getBool(from: bool)
        }

        return viewModel
    }

    private func buildShowNewSettings() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Show new Cards Settings"
        viewModel.boolean.value = flags.showNewSettings
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, bool in
            observer.flags.showNewSettings = GlobalHelpers
                .getBool(from: bool)
        }

        return viewModel
    }

    private func buildDownloadBetaFirmware() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Download Beta Firmware"
        viewModel.boolean.value = flags.downloadBetaFirmware
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, bool in
            observer.flags.downloadBetaFirmware = GlobalHelpers
                .getBool(from: bool)
        }

        return viewModel
    }

    private func buildDownloadAlphaFirmware() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Download Alpha Firmware (This overrides above settings)"
        viewModel.boolean.value = flags.downloadAlphaFirmware
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, bool in
            observer.flags.downloadAlphaFirmware = GlobalHelpers
                .getBool(from: bool)
        }

        return viewModel
    }

    private func buildAutoSyncGattHistoryForRuuviAir() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Auto sync Ruuvi Air GATT history on graph open"
        viewModel.boolean.value = flags.autoSyncGattHistoryForRuuviAir
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, bool in
            observer.flags.autoSyncGattHistoryForRuuviAir = GlobalHelpers
                .getBool(from: bool)
        }

        return viewModel
    }

    private func buildAutoSyncGattHistoryForRuuviAirMinimumLastSyncDateAgeMinutes() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Auto sync Ruuvi Air minimum age since last sync date"
        viewModel.integer.value = flags.autoSyncGattHistoryForRuuviAirMinimumLastSyncDateAgeMinutes
        viewModel.unit = .minutes
        viewModel.type.value = .stepper

        bind(viewModel.integer, fire: false) { observer, value in
            observer.flags.autoSyncGattHistoryForRuuviAirMinimumLastSyncDateAgeMinutes = max(0, value.bound)
        }

        return viewModel
    }

    private func buildAllowConcurrentGattSyncForMultipleSensors() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Allow multiple sensors GATT sync"
        viewModel.boolean.value = flags.allowConcurrentGattSyncForMultipleSensors
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, bool in
            observer.flags.allowConcurrentGattSyncForMultipleSensors = GlobalHelpers
                .getBool(from: bool)
        }

        return viewModel
    }

    private func buildShowDashboardSensorSearch() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Show dashboard sensor search"
        viewModel.boolean.value = flags.showDashboardSensorSearch
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, bool in
            observer.flags.showDashboardSensorSearch = GlobalHelpers
                .getBool(from: bool)
        }

        return viewModel
    }

    private func buildCloudHistoryAggregation() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Enable longer history"
        viewModel.boolean.value = flags.cloudHistoryAggregation
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher
        bind(viewModel.boolean, fire: false) { observer, value in
            observer.flags.cloudHistoryAggregation = GlobalHelpers.getBool(from: value)
        }
        return viewModel
    }

    private func buildUseHistoryDurationPresets() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Use preset history durations"
        viewModel.boolean.value = flags.useHistoryDurationPresets
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher
        bind(viewModel.boolean, fire: false) { observer, value in
            observer.flags.useHistoryDurationPresets = GlobalHelpers.getBool(from: value)
        }
        return viewModel
    }

    private func buildMeasurementStaleTimeout() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Outdated measurement timeout"
        viewModel.integer.value = flags.measurementStaleTimeoutSeconds
        viewModel.unit = .seconds
        viewModel.type.value = .stepper
        viewModel.integerEditor = DefaultsIntegerEditorConfiguration(
            range: RuuviMeasurementFreshness.allowedTimeoutSeconds,
            message: "Enter a timeout in seconds (minimum 1). Applies to dashboard and sensor cards.",
            presets: [
                .init(title: "1 second (testing)", value: 1),
                .init(title: "1 hour (default)", value: RuuviMeasurementFreshness.defaultTimeoutSeconds),
            ],
            formatValue: { "\($0) \(RuuviLocalization.Defaults.Interval.Sec.string)" }
        )
        bind(viewModel.integer, fire: false) { observer, value in
            observer.flags.measurementStaleTimeoutSeconds = value.bound
        }
        return viewModel
    }

    private func buildMarketingConsentPromptInterval() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Marketing consent prompt interval"
        viewModel.integer.value = RuuviMarketingConsentPromptInterval.normalized(
            flags.marketingConsentPromptIntervalMinutes
        )
        viewModel.unit = .minutes
        viewModel.type.value = .stepper
        let defaultMinutes = RuuviMarketingConsentPromptInterval.defaultMinutes
        viewModel.integerEditor = DefaultsIntegerEditorConfiguration(
            range: RuuviMarketingConsentPromptInterval.allowedMinutes,
            message: "Choose a preset or enter an interval in minutes (minimum 1).",
            presets: [
                .init(title: "1 minute (testing)",
                      value: RuuviMarketingConsentPromptInterval.allowedMinutes.lowerBound),
                .init(title: "\(DefaultsIntegerEditorConfiguration.formatMinutes(defaultMinutes)) (default)",
                      value: defaultMinutes),
            ],
            formatValue: DefaultsIntegerEditorConfiguration.formatMinutes
        )

        bind(viewModel.integer, fire: false) { observer, value in
            observer.flags.marketingConsentPromptIntervalMinutes = RuuviMarketingConsentPromptInterval.normalized(
                value.bound
            )
        }

        return viewModel
    }

    private func buildShowMarketingPreference() -> DefaultsViewModel {
        let viewModel = DefaultsViewModel()
        viewModel.title = "Show marketing preference"
        viewModel.boolean.value = flags.showMarketingPreference
        viewModel.hideStatusLabel.value = !settings.showSwitchStatusLabel
        viewModel.type.value = .switcher

        bind(viewModel.boolean, fire: false) { observer, bool in
            observer.flags.showMarketingPreference = GlobalHelpers
                .getBool(from: bool)
        }

        return viewModel
    }

}

extension DefaultsPresenter {
    private func changeRuuviCloudEndpoint(useDevServer: Bool?) {
        appGroupDefaults?.set(
            useDevServer,
            forKey: AppGroupConstants.useDevServerKey
        )
        WidgetCenter.shared.reloadTimelines(
            ofKind: AppAssemblyConstants.simpleWidgetKindId
        )
        WidgetCenter.shared.reloadTimelines(
            ofKind: AppAssemblyConstants.multiSensorWidgetKindId
        )
        NotificationCenter
            .default
            .post(
                name: .NetworkSyncDidFailForAuthorization,
                object: self,
                userInfo: nil
            )
        output?.defaultsModuleDidDismiss(module: self)
    }
}

// swiftlint:enable file_length
