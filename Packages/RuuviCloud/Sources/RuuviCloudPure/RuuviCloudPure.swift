import BTKit
// swiftlint:disable file_length
import Foundation
import CryptoKit
import Future
import RuuviOntology
import RuuviPool
import RuuviUser

// swiftlint:disable:next type_body_length
public final class RuuviCloudPure: RuuviCloud {
    private let user: RuuviUser
    private let api: RuuviCloudApi
    private let pool: RuuviPool?

    public init(
        api: RuuviCloudApi,
        user: RuuviUser,
        pool: RuuviPool?
    ) {
        self.api = api
        self.user = user
        self.pool = pool
    }

    public var historyCacheScope: String? {
        guard let key = user.apiKey, let environment = api.historyCacheEnvironment else { return nil }
        return SHA256.hash(data: Data((environment + "\n" + key).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @available(iOS 15.0, macOS 12.0, *)
    public func loadHistoryPage(_ query: CloudHistoryPageQuery) async throws -> CloudHistoryPage {
        guard let key = user.apiKey else { throw CloudGraphError.unauthorized }
        let response = try await api.loadHistoryPage(query, authorization: key)
        try Task.checkCancellation()
        guard user.apiKey == key else { throw CloudGraphError.unauthorized }
        return response
    }

    @available(iOS 15.0, macOS 12.0, *)
    public func loadGraph(_ query: CloudGraphQuery) async throws -> CloudGraphResponse {
        guard let key = user.apiKey else { throw CloudGraphError.unauthorized }
        let response = try await api.loadGraph(query, authorization: key)
        try Task.checkCancellation()
        guard user.apiKey == key else { throw CloudGraphError.unauthorized }
        return response
    }

    @discardableResult
    public func loadAlerts() -> Future<[RuuviCloudSensorAlerts], RuuviCloudError> {
        let promise = Promise<[RuuviCloudSensorAlerts], RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiGetAlertsRequest()
        api.getAlerts(request, authorization: apiKey)
            .on(success: { response in
                promise.succeed(value: response.sensors ?? [])
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    // swiftlint:disable:next function_parameter_count
    public func setAlert(
        type: RuuviCloudAlertType,
        settingType: RuuviCloudAlertSettingType,
        isEnabled: Bool,
        min: Double?,
        max: Double?,
        counter: Int?,
        delay: Int?,
        description: String?,
        for macId: MACIdentifier
    ) -> Future<Void, RuuviCloudError> {
        notifyListener(state: .loading, macId: macId.mac)
        let promise = Promise<Void, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            notifyListener(state: .failed, macId: macId.mac)
            return promise.future
        }
        let request = RuuviCloudApiPostAlertRequest(
            sensor: macId.value,
            enabled: isEnabled,
            type: type,
            min: min,
            max: max,
            description: description,
            counter: counter,
            delay: delay,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postAlert(request, authorization: apiKey)
            .on(success: { [weak self] _ in
                self?.notifyListener(state: .success, macId: macId.mac)
                promise.succeed(value: ())
            }, failure: { [weak self] error in
                let uniqueKey = macId.value + "-" + type.rawValue + "-" + settingType.rawValue
                RuuviCloudAlertRetry.persist(
                    error: error,
                    isCurrentSession: self?.user.apiKey == apiKey,
                    enqueue: {
                        self?.createQueuedRequest(from: request, type: .alert, uniqueKey: uniqueKey)
                    }
                ).on(failure: { error in
                    self?.notifyListener(state: .failed, macId: macId.mac)
                    promise.fail(error: error)
                })
            })
        promise.future.on(completion: { [weak self] in
            self?.notifyListener(state: .complete, macId: macId.mac)
        })
        return promise.future
    }

    @discardableResult
    public func set(temperatureUnit: TemperatureUnit) -> Future<TemperatureUnit, RuuviCloudError> {
        let promise = Promise<TemperatureUnit, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .unitTemperature,
            value: temperatureUnit.ruuviCloudApiSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: temperatureUnit)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.unitTemperature.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(temperatureAccuracy: MeasurementAccuracyType) -> Future<MeasurementAccuracyType, RuuviCloudError> {
        let promise = Promise<MeasurementAccuracyType, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .accuracyTemperature,
            value: temperatureAccuracy.value.ruuviCloudApiSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: temperatureAccuracy)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.accuracyTemperature.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(humidityUnit: HumidityUnit) -> Future<HumidityUnit, RuuviCloudError> {
        let promise = Promise<HumidityUnit, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .unitHumidity,
            value: humidityUnit.ruuviCloudApiSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: humidityUnit)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.unitHumidity.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(humidityAccuracy: MeasurementAccuracyType) -> Future<MeasurementAccuracyType, RuuviCloudError> {
        let promise = Promise<MeasurementAccuracyType, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .accuracyHumidity,
            value: humidityAccuracy.value.ruuviCloudApiSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: humidityAccuracy)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.accuracyHumidity.rawValue
                )
                promise.fail(error: .api(error))
        })
        return promise.future
    }

    @discardableResult
    public func set(userSetting: RuuviCloudApiSetting, value: String) -> Future<String, RuuviCloudError> {
        let promise = Promise<String, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: userSetting,
            value: value,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: value)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: userSetting.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(pressureUnit: UnitPressure) -> Future<UnitPressure, RuuviCloudError> {
        let promise = Promise<UnitPressure, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .unitPressure,
            value: pressureUnit.ruuviCloudApiSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: pressureUnit)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.unitPressure.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(pressureAccuracy: MeasurementAccuracyType) -> Future<MeasurementAccuracyType, RuuviCloudError> {
        let promise = Promise<MeasurementAccuracyType, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .accuracyPressure,
            value: pressureAccuracy.value.ruuviCloudApiSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: pressureAccuracy)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.accuracyPressure.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(showAllData: Bool) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .chartShowAllPoints,
            value: showAllData.chartBoolSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: showAllData)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.chartShowAllPoints.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(drawDots: Bool) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .chartDrawDots,
            value: drawDots.chartBoolSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: drawDots)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.chartDrawDots.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(chartDuration: Int) -> Future<Int, RuuviCloudError> {
        let promise = Promise<Int, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .chartViewPeriod,
            value: chartDuration.ruuviCloudApiSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: chartDuration)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.chartViewPeriod.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(showMinMaxAvg: Bool) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .chartShowMinMaxAverage,
            value: showMinMaxAvg.chartBoolSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: showMinMaxAvg)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.chartShowMinMaxAverage.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(cloudMode: Bool) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .cloudModeEnabled,
            value: cloudMode.chartBoolSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: cloudMode)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.cloudModeEnabled.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(dashboard: Bool) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .dashboardEnabled,
            value: dashboard.chartBoolSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: dashboard)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.dashboardEnabled.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(dashboardType: DashboardType) -> Future<DashboardType, RuuviCloudError> {
        let promise = Promise<DashboardType, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .dashboardType,
            value: dashboardType.rawValue,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: dashboardType)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.dashboardType.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(dashboardTapActionType: DashboardTapActionType) ->
    Future<DashboardTapActionType, RuuviCloudError> {
        let promise = Promise<DashboardTapActionType, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .dashboardTapActionType,
            value: dashboardTapActionType.rawValue,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: dashboardTapActionType)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.dashboardTapActionType.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(disableEmailAlert: Bool) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .emailAlertDisabled,
            value: disableEmailAlert.chartBoolSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: disableEmailAlert)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.emailAlertDisabled.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(disablePushAlert: Bool) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .pushAlertDisabled,
            value: disablePushAlert.chartBoolSettingString,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: disablePushAlert)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.pushAlertDisabled.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func getMarketingConsent() -> Future<RuuviCloudMarketingConsent, RuuviCloudError> {
        let promise = Promise<RuuviCloudMarketingConsent, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        api.getMarketingConsent(authorization: apiKey)
            .on(success: { [weak self] response in
                guard self?.user.apiKey == apiKey else {
                    promise.fail(error: .notAuthorized)
                    return
                }
                promise.succeed(value: response)
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(marketingPreference: Bool) -> Future<RuuviCloudMarketingConsent, RuuviCloudError> {
        let promise = Promise<RuuviCloudMarketingConsent, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiSetMarketingConsentRequest(
            consent: marketingPreference,
            silent: true,
            language: Bundle.main.preferredLocalizations.first ?? "en"
        )
        api.setMarketingConsent(request, authorization: apiKey)
            .on(success: { [weak self] response in
                guard self?.user.apiKey == apiKey else {
                    promise.fail(error: .notAuthorized)
                    return
                }
                promise.succeed(value: response)
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(profileLanguageCode: String) -> Future<String, RuuviCloudError> {
        set(profileLanguageCode: profileLanguageCode, timestamp: Int(Date().timeIntervalSince1970))
    }

    @discardableResult
    public func set(profileLanguageCode: String, timestamp: Int) -> Future<String, RuuviCloudError> {
        let promise = Promise<String, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .profileLanguageCode,
            value: profileLanguageCode,
            timestamp: timestamp
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: profileLanguageCode)
            }, failure: { [weak self] error in
                if case .api(.erConflict) = error {
                    promise.fail(error: .api(error))
                    return
                }
                guard self?.user.apiKey == apiKey else {
                    promise.fail(error: .notAuthorized)
                    return
                }
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.profileLanguageCode.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func set(dashboardSensorOrder: [String]) -> Future<[String], RuuviCloudError> {
        let promise = Promise<[String], RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiPostSettingRequest(
            name: .dashboardSensorOrder,
            value: RuuviCloudApiHelper.jsonStringFromArray(dashboardSensorOrder),
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.postSetting(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: dashboardSensorOrder)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .settings,
                    uniqueKey: RuuviCloudApiSetting.dashboardSensorOrder.rawValue
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func getCloudSettings() -> Future<RuuviCloudSettings?, RuuviCloudError> {
        let promise = Promise<RuuviCloudSettings?, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiGetSettingsRequest()
        api.getSettings(request, authorization: apiKey)
            .on(success: { [weak self] response in
                guard self?.user.apiKey == apiKey else {
                    promise.fail(error: .notAuthorized)
                    return
                }
                promise.succeed(value: response.settings)
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func resetImage(
        for macId: MACIdentifier
    ) -> Future<Void, RuuviCloudError> {
        let promise = Promise<Void, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiSensorImageUploadRequest(
            sensor: macId.value,
            action: .reset
        )
        api.resetImage(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: ())
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .uploadImage,
                    uniqueKey: macId.value + "-uploadImage"
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    private let imageUploadLock = NSRecursiveLock()
    private var imageUploads: [String: (date: Date, future: Future<URL, RuuviCloudError>)] = [:]

    public func upload(
        imageData: Data,
        mimeType: MimeType,
        lastUpdated: Date,
        progress: ((MACIdentifier, Double) -> Void)?,
        isCurrentSelection: (() -> Bool)? = nil,
        for macId: MACIdentifier
    ) -> Future<URL, RuuviCloudError> {
        let session = user.apiKey
        let key = (session ?? "") + macId.value
        imageUploadLock.lock()
        let previous = imageUploads[key]
        if let previous, previous.date == lastUpdated {
            imageUploadLock.unlock()
            return previous.future
        }
        let result = Promise<URL, RuuviCloudError>()
        if let previous, previous.date > lastUpdated {
            imageUploadLock.unlock()
            result.fail(error: .api(.api(.erConflict)))
            return result.future
        }
        imageUploads[key] = (lastUpdated, result.future)
        imageUploadLock.unlock()
        result.future.on(completion: {
            self.imageUploadLock.lock()
            if self.imageUploads[key]?.date == lastUpdated { self.imageUploads.removeValue(forKey: key) }
            self.imageUploadLock.unlock()
        })
        let start = {
            guard self.user.apiKey == session else {
                result.fail(error: .notAuthorized)
                return
            }
            self.imageUploadLock.lock()
            let isLatest = self.imageUploads[key]?.date == lastUpdated
            self.imageUploadLock.unlock()
            guard isLatest, isCurrentSelection?() != false else {
                result.fail(error: .api(.api(.erConflict)))
                return
            }
            self.performImageUpload(
                imageData: imageData, mimeType: mimeType, lastUpdated: lastUpdated, progress: progress,
                isCurrentSelection: isCurrentSelection, for: macId
            ).on(success: { result.succeed(value: $0) }, failure: { result.fail(error: $0) })
        }
        // Serialize different selections for a sensor; coalesce simultaneous copies of the same selection.
        if let previous { previous.future.on(completion: { start() }) } else { start() }
        return result.future
    }

    // swiftlint:disable:next function_parameter_count
    private func performImageUpload(
        imageData: Data,
        mimeType: MimeType,
        lastUpdated: Date,
        progress: ((MACIdentifier, Double) -> Void)?,
        isCurrentSelection: (() -> Bool)?,
        for macId: MACIdentifier
    ) -> Future<URL, RuuviCloudError> {
        let promise = Promise<URL, RuuviCloudError>()
        guard let apiKey = user.apiKey else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let requestModel = RuuviCloudApiSensorImageUploadRequest(
            sensor: macId.value,
            action: .upload,
            mimeType: mimeType
        )
        api.uploadImage(
            requestModel,
            imageData: imageData,
            authorization: apiKey,
            uploadProgress: { percentage in
                progress?(macId, percentage)
            }
        ).on(success: { response in
            guard self.user.apiKey == apiKey else {
                promise.fail(error: .notAuthorized)
                return
            }
            let cleanup = self.pool?.deleteQueuedImageUploads(for: macId, through: lastUpdated)
            if let cleanup {
                cleanup.on(completion: { promise.succeed(value: response.uploadURL) })
            } else {
                promise.succeed(value: response.uploadURL)
            }
        }, failure: { [weak self] error in
            guard let self, self.user.apiKey == apiKey else {
                promise.fail(error: .notAuthorized)
                return
            }
            guard isCurrentSelection?() != false else {
                promise.fail(error: .api(error))
                return
            }
            guard let queued = self.createQueuedRequest(
                from: requestModel,
                additionalData: imageData,
                requestDate: lastUpdated,
                type: .uploadImage,
                uniqueKey: macId.value + "-uploadImage"
            ) else {
                promise.fail(error: .api(error))
                return
            }
            // Finish only after the retry payload and original selection time are persisted.
            queued.on(completion: { promise.fail(error: .api(error)) })
        })
        return promise.future
    }

    @discardableResult
    public func updateSensorSettings(
        for sensor: RuuviTagSensor,
        types: [String],
        values: [String],
        timestamp: Int?
    ) -> Future<AnyRuuviTagSensor, RuuviCloudError> {
        let promise = Promise<AnyRuuviTagSensor, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }

        guard types.count == values.count else {
            promise.fail(error: .api(.badParameters))
            return promise.future
        }

        let request = RuuviCloudApiPostSensorSettingsRequest(
            sensor: sensor.id,
            type: types,
            value: values,
            timestamp: timestamp ?? Int(Date().timeIntervalSince1970)
        )

        api.postSensorSettings(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: sensor.any)
            }, failure: { [weak self] error in
                self?.createQueuedRequest(
                    from: request,
                    type: .sensorSettings,
                    uniqueKey: sensor.id + "-sensor-settings"
                )
                promise.fail(error: .api(error))
            })

        return promise.future
    }

    public func update(
        temperatureOffset: Double?,
        humidityOffset: Double?,
        pressureOffset: Double?,
        for sensor: RuuviTagSensor
    ) -> Future<AnyRuuviTagSensor, RuuviCloudError> {
        let promise = Promise<AnyRuuviTagSensor, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiSensorUpdateRequest(
            sensor: sensor.id,
            name: sensor.name,
            offsetTemperature: temperatureOffset,
            offsetHumidity: humidityOffset,
            offsetPressure: pressureOffset,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.update(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: sensor.any)
            }, failure: { [weak self] error in

                var keySuffix: String = ""
                if temperatureOffset != nil {
                    keySuffix = "-temperatureOffset"
                } else if humidityOffset != nil {
                    keySuffix = "-humidityOffset"
                } else if pressureOffset != nil {
                    keySuffix = "-pressureOffset"
                }
                let uniqueKey = sensor.id + keySuffix

                self?.createQueuedRequest(
                    from: request,
                    type: .sensor,
                    uniqueKey: uniqueKey
                )

                promise.fail(error: .api(error))
            })
        return promise.future
    }

    public func update(
        name: String,
        for sensor: RuuviTagSensor
    ) -> Future<AnyRuuviTagSensor, RuuviCloudError> {
        notifyListener(state: .loading, macId: sensor.id)
        let promise = Promise<AnyRuuviTagSensor, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            notifyListener(state: .failed, macId: sensor.id)
            return promise.future
        }
        let request = RuuviCloudApiSensorUpdateRequest(
            sensor: sensor.id,
            name: name,
            offsetTemperature: nil,
            offsetHumidity: nil,
            offsetPressure: nil,
            timestamp: Int(Date().timeIntervalSince1970)
        )
        api.update(request, authorization: apiKey)
            .on(success: { [weak self] _ in
                promise.succeed(value: sensor.with(name: name).any)
                self?.notifyListener(state: .success, macId: sensor.id)
            }, failure: { [weak self] error in
                let uniqueKey = sensor.id + "-name"
                self?.createQueuedRequest(
                    from: request,
                    type: .sensor,
                    uniqueKey: uniqueKey
                )
                promise.fail(error: .api(error))
                self?.notifyListener(state: .failed, macId: sensor.id)
            }, completion: { [weak self] in
                self?.notifyListener(state: .complete, macId: sensor.id)
            })
        return promise.future
    }

    public func loadShared(for sensor: RuuviTagSensor) -> Future<Set<AnyShareableSensor>, RuuviCloudError> {
        let promise = Promise<Set<AnyShareableSensor>, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiGetSensorsRequest(sensor: sensor.id)
        api.sensors(request, authorization: apiKey)
            .on(success: { response in
                let arrayOfAny = response.sensors?.map(\.shareableSensor.any)
                let setOfAny = Set<AnyShareableSensor>(arrayOfAny ?? [])
                promise.succeed(value: setOfAny)
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func checkOwner(macId: MACIdentifier) -> Future<(String?, String?), RuuviCloudError> {
        let promise = Promise<(String?, String?), RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiGetSensorsRequest(sensor: macId.mac)
        api.owner(request, authorization: apiKey)
            .on(success: { response in
                promise.succeed(value: (response.email, response.sensor))
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    // swiftlint:disable:next function_parameter_count function_body_length
    public func loadSensorsDense(
        for sensor: RuuviTagSensor?,
        measurements: Bool?,
        sharedToOthers: Bool?,
        sharedToMe: Bool?,
        alerts: Bool?,
        settings: Bool?
    ) -> Future<[RuuviCloudSensorDense], RuuviCloudError> {
        let promise = Promise<[RuuviCloudSensorDense], RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiGetSensorsDenseRequest(
            sensor: sensor?.id,
            measurements: measurements,
            sharedToMe: sharedToMe,
            sharedToOthers: sharedToOthers,
            alerts: alerts,
            settings: settings
        )
        api.sensorsDense(request, authorization: apiKey)
            .on(success: { [weak self] response in
                let arrayOfAny = response.sensors?.compactMap { sensor in
                    let ownerEmail = sensor.owner.lowercased()
                    let userEmail = self?.user.email?.lowercased()
                    let isOwner = ownerEmail == userEmail
                    return RuuviCloudSensorDense(
                        sensor: CloudSensorStruct(
                            id: sensor.sensor,
                            serviceUUID: nil,
                            name: sensor.name,
                            isClaimed: true,
                            isOwner: isOwner,
                            owner: ownerEmail,
                            ownersPlan: sensor.subscription?.subscriptionName,
                            picture: URL(string: sensor.picture),
                            offsetTemperature: sensor.offsetTemperature,
                            offsetHumidity: sensor.offsetHumidity,
                            offsetPressure: sensor.offsetPressure,
                            isCloudSensor: true,
                            canShare: sensor.canShare,
                            sharedTo: sensor.sharedTo ?? [],
                            sharedToPending: sensor.sharedToPending ?? [],
                            maxHistoryDays: sensor.subscription?.maxHistoryDays,
                            lastUpdated: sensor.lastUpdatedDate
                        ),
                        record: self?.decodeSensorRecord(
                            macId: sensor.sensor.mac,
                            record: sensor.lastMeasurement
                        ),
                        alerts: sensor.alerts,
                        subscription: sensor.subscription,
                        settings: sensor.settings.map {
                            RuuviCloudSensorSettings(
                                displayOrderCodes: $0.displayOrderCodes,
                                defaultDisplayOrder: $0.defaultDisplayOrder,
                                displayOrderLastUpdated: $0.displayOrderLastUpdatedDate,
                                defaultDisplayOrderLastUpdated: $0.defaultDisplayOrderLastUpdatedDate,
                                description: $0.description,
                                descriptionLastUpdated: $0.descriptionLastUpdatedDate
                            )
                        }
                    )
                }
                promise.succeed(value: arrayOfAny ?? [])
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    public func share(macId: MACIdentifier, with email: String) -> Future<ShareSensorResponse, RuuviCloudError> {
        let promise = Promise<ShareSensorResponse, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiShareRequest(user: email, sensor: macId.value)
        api.share(request, authorization: apiKey)
            .on(success: { response in
                let result = ShareSensorResponse(
                    macId: response.sensor?.mac,
                    invited: response.invited
                )
                promise.succeed(value: result)
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    public func unshare(macId: MACIdentifier, with email: String?) -> Future<MACIdentifier, RuuviCloudError> {
        let promise = Promise<MACIdentifier, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiShareRequest(user: email, sensor: macId.value)
        api.unshare(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: macId)
            }, failure: { [weak self] error in
                guard let email
                else {
                    promise.fail(error: .api(error))
                    return
                }
                let uniqueKey = macId.mac + "-unshare-" + email
                self?.createQueuedRequest(
                    from: request,
                    type: .unshare,
                    uniqueKey: uniqueKey
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    public func claim(
        name: String,
        macId: MACIdentifier
    ) -> Future<MACIdentifier?, RuuviCloudError> {
        let promise = Promise<MACIdentifier?, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiClaimRequest(name: name, sensor: macId.value)
        api.claim(request, authorization: apiKey)
            .on(success: { response in
                promise.succeed(value: response.sensor?.mac)
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    @discardableResult
    public func contest(
        macId: MACIdentifier,
        secret: String
    ) -> Future<MACIdentifier?, RuuviCloudError> {
        let promise = Promise<MACIdentifier?, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiContestRequest(sensor: macId.value, secret: secret)
        api.contest(request, authorization: apiKey)
            .on(success: { response in
                promise.succeed(value: response.sensor?.mac)
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    public func unclaim(
        macId: MACIdentifier,
        removeCloudHistory: Bool
    ) -> Future<MACIdentifier, RuuviCloudError> {
        let promise = Promise<MACIdentifier, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiUnclaimRequest(
            sensor: macId.value,
            deleteData: removeCloudHistory
        )
        api.unclaim(request, authorization: apiKey)
            .on(success: { _ in
                promise.succeed(value: macId)
            }, failure: { [weak self] error in
                let uniqueKey = macId.mac + "-unclaim"
                self?.createQueuedRequest(
                    from: request,
                    type: .unclaim,
                    uniqueKey: uniqueKey
                )
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    public func requestCode(email: String) -> Future<String?, RuuviCloudError> {
        let promise = Promise<String?, RuuviCloudError>()
        let request = RuuviCloudApiRegisterRequest(email: email)
        api.register(request)
            .on(success: { response in
                promise.succeed(value: response.email)
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    public func validateCode(code: String, email: String) -> Future<ValidateCodeResponse, RuuviCloudError> {
        let promise = Promise<ValidateCodeResponse, RuuviCloudError>()
        let request = RuuviCloudApiVerifyRequest(token: code, email: email)
        api.verify(request)
            .on(success: { response in
                guard let email = response.email,
                      let accessToken = response.accessToken
                else {
                    return promise.fail(error: .api(.api(.erInternal)))
                }
                let result = ValidateCodeResponse(
                    email: email,
                    apiKey: accessToken
                )
                promise.succeed(value: result)
            }, failure: { error in
                promise.fail(error: .api(error))
            })
        return promise.future
    }

    public func deleteAccount(email: String) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudApiAccountDeleteRequest(email: email)
        api.deleteAccount(
            request,
            authorization: apiKey
        )
        .on(success: { response in
            promise.succeed(value: response.email == email)
        }, failure: { error in
            promise.fail(error: .api(error))
        })
        return promise.future
    }

    // swiftlint:disable:next function_parameter_count
    public func registerPNToken(
        token: String,
        type: String,
        name: String?,
        data: String?,
        params: [String: String]?,
        authorization: String
    ) -> Future<Int, RuuviCloudError> {
        let promise = Promise<Int, RuuviCloudError>()
        let request = RuuviCloudPNTokenRegisterRequest(
            token: token,
            type: type,
            name: name,
            data: data,
            params: params
        )
        api.registerPNToken(
            request,
            authorization: authorization
        )
        .on(success: { response in
            promise.succeed(value: response.id)
        }, failure: { error in
            promise.fail(error: .api(error))
        })
        return promise.future
    }

    public func unregisterPNToken(
        token: String?,
        tokenId: Int?,
        authorization: String
    ) -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        let request = RuuviCloudPNTokenUnregisterRequest(
            token: token,
            id: tokenId
        )
        api.unregisterPNToken(
            request,
            authorization: authorization
        )
        .on(success: { _ in
            promise.succeed(value: true)
        }, failure: { error in
            promise.fail(error: .api(error))
        })
        return promise.future
    }

    public func listPNTokens() -> Future<[RuuviCloudPNToken], RuuviCloudError> {
        let promise = Promise<[RuuviCloudPNToken], RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        let request = RuuviCloudPNTokenListRequest()
        api.listPNTokens(
            request,
            authorization: apiKey
        ).on(success: { response in
            let tokens = response.anyTokens
            promise.succeed(value: tokens)
        }, failure: { error in
            promise.fail(error: .api(error))
        })
        return promise.future
    }

    public func loadSensors() -> Future<[AnyCloudSensor], RuuviCloudError> {
        let promise = Promise<[AnyCloudSensor], RuuviCloudError>()
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }
        api.user(authorization: apiKey).on(success: { response in
            let email = response.email
            let sensors = response.sensors.map { $0.with(email: email).any }
            promise.succeed(value: sensors)
        }, failure: { error in
            promise.fail(error: .api(error))
        })
        return promise.future
    }

    @discardableResult
    public func loadRecords(
        macId: MACIdentifier,
        since: Date,
        until: Date?
    ) -> Future<[AnyRuuviTagSensorRecord], RuuviCloudError> {
        let promise = Promise<[AnyRuuviTagSensorRecord], RuuviCloudError>()
        loadRecordsByChunk(
            macId: macId,
            since: since,
            until: until,
            records: [],
            chunkSize: 5000, // TODO: @rinat replace with setting
            promise: promise
        )
        return promise.future
    }

    // swiftlint:disable:next function_parameter_count
    private func loadRecordsByChunk(
        macId: MACIdentifier,
        since: Date,
        until: Date?,
        records: [AnyRuuviTagSensorRecord],
        chunkSize: Int,
        promise: Promise<[AnyRuuviTagSensorRecord], RuuviCloudError>
    ) {
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return
        }
        let request = RuuviCloudApiGetSensorRequest(
            sensor: macId.value,
            until: until?.timeIntervalSince1970,
            since: since.timeIntervalSince1970,
            limit: chunkSize,
            sort: .asc
        )
        api.getSensorData(request, authorization: apiKey)
            .on(success: { [weak self] response in
                guard let sSelf = self else { return }
                let fetchedRecords = sSelf.decodeSensorRecords(macId: macId, response: response)
                // Offset is to check whether we have recent minute data. (Current time + 1 min)
                let offset = Date().addingTimeInterval(1 * 60)
                if let lastRecord = fetchedRecords.last,
                   !records.contains(lastRecord) {
                    let loadable =
                        (until != nil && lastRecord.date < until!) || lastRecord.date > offset
                    if loadable {
                        sSelf.loadRecordsByChunk(
                            macId: macId,
                            since: lastRecord.date,
                            until: until,
                            records: records + fetchedRecords,
                            chunkSize: chunkSize,
                            promise: promise
                        )
                    } else {
                        promise.succeed(value: records + fetchedRecords)
                    }
                } else {
                    promise.succeed(value: records + fetchedRecords)
                }
            }, failure: { error in
                promise.fail(error: .api(error))
            })
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    public func executeQueuedRequest(from request: RuuviCloudQueuedRequest)
    -> Future<Bool, RuuviCloudError> {
        let promise = Promise<Bool, RuuviCloudError>()
        if request.type == .uploadImage,
           let body = request.requestBodyData,
           let image = try? JSONDecoder().decode(RuuviCloudApiSensorImageUploadRequest.self, from: body),
           image.action == .reset {
            // Keep the reset API available, but never replay an old reset from the queue.
            promise.succeed(value: true)
            return promise.future
        }
        guard let apiKey = user.apiKey
        else {
            promise.fail(error: .notAuthorized)
            return promise.future
        }

        guard let type = request.type,
              let requestBody = request.requestBodyData
        else {
            promise.fail(error: .api(.badParameters))
            return promise.future
        }

        let decoder = JSONDecoder()
        switch type {
        case .sensor:
            do {
                let request = try decoder.decode(
                    RuuviCloudApiSensorUpdateRequest.self,
                    from: requestBody
                )

                api.update(request, authorization: apiKey)
                    .on(success: { _ in
                        promise.succeed(value: true)
                    }, failure: { error in
                        promise.fail(error: .api(error))
                    })
            } catch {
                promise.fail(error: .api(.parsing(error)))
            }
        case .unclaim:
            do {
                let request = try decoder.decode(
                    RuuviCloudApiUnclaimRequest.self,
                    from: requestBody
                )

                api.unclaim(request, authorization: apiKey)
                    .on(success: { _ in
                        promise.succeed(value: true)
                    }, failure: { error in
                        promise.fail(error: .api(error))
                    })
            } catch {
                promise.fail(error: .api(.parsing(error)))
            }
        case .unshare:
            do {
                let request = try decoder.decode(
                    RuuviCloudApiShareRequest.self,
                    from: requestBody
                )

                api.unshare(request, authorization: apiKey)
                    .on(success: { _ in
                        promise.succeed(value: true)
                    }, failure: { error in
                        promise.fail(error: .api(error))
                    })
            } catch {
                promise.fail(error: .api(.parsing(error)))
            }
        case .alert:
            do {
                let request = try decoder.decode(
                    RuuviCloudApiPostAlertRequest.self,
                    from: requestBody
                )

                api.postAlert(request, authorization: apiKey)
                    .on(success: { _ in
                        promise.succeed(value: true)
                    }, failure: { error in
                        promise.fail(error: .api(error))
                    })
            } catch {
                promise.fail(error: .api(.parsing(error)))
            }
        case .settings:
            do {
                let request = try decoder.decode(
                    RuuviCloudApiPostSettingRequest.self,
                    from: requestBody
                )

                api.postSetting(request, authorization: apiKey)
                    .on(success: { _ in
                        promise.succeed(value: true)
                    }, failure: { error in
                        promise.fail(error: .api(error))
                    })
            } catch {
                promise.fail(error: .api(.parsing(error)))
            }
        case .sensorSettings:
            do {
                let request = try decoder.decode(
                    RuuviCloudApiPostSensorSettingsRequest.self,
                    from: requestBody
                )

                api.postSensorSettings(request, authorization: apiKey)
                    .on(success: { _ in
                        promise.succeed(value: true)
                    }, failure: { error in
                        promise.fail(error: .api(error))
                    })
            } catch {
                promise.fail(error: .api(.parsing(error)))
            }
        case .uploadImage:
            do {
                let model = try decoder.decode(RuuviCloudApiSensorImageUploadRequest.self, from: requestBody)
                guard model.action == .upload, let imageData = request.additionalData else {
                    promise.fail(error: .api(.badParameters))
                    return promise.future
                }
                api.uploadImage(model, imageData: imageData, authorization: apiKey, uploadProgress: nil)
                    .on(success: { _ in
                        promise.succeed(value: true)
                    }, failure: { error in
                        promise.fail(error: .api(error))
                    })
            } catch {
                promise.fail(error: .api(.parsing(error)))
            }
        default:
            break
        }
        return promise.future
    }

    private func decodeSensorRecords(
        macId: MACIdentifier,
        response: RuuviCloudApiGetSensorResponse
    ) -> [AnyRuuviTagSensorRecord] {
        let decoder = Ruuvi.decoder
        guard let measurements = response.measurements
        else {
            return []
        }
        return measurements.compactMap { measurement in
            guard let rssi = measurement.rssi,
                  let data = measurement.data,
                  let device = decoder.decodeNetwork(
                      uuid: macId.value,
                      rssi: rssi,
                      isConnectable: true,
                      payload: data
                  ),
                  let tag = device.ruuvi?.tag
            else {
                return nil
            }
            return RuuviTagSensorRecordStruct(
                luid: nil,
                date: measurement.date,
                source: .ruuviNetwork,
                macId: macId,
                rssi: rssi,
                version: tag.version,
                temperature: tag.temperature,
                humidity: tag.humidity,
                pressure: tag.pressure,
                acceleration: tag.acceleration,
                voltage: tag.voltage,
                movementCounter: tag.movementCounter,
                measurementSequenceNumber: tag.measurementSequenceNumber,
                txPower: tag.txPower,
                pm1: tag.pm1,
                pm25: tag.pm25,
                pm4: tag.pm4,
                pm10: tag.pm10,
                co2: tag.co2,
                voc: tag.voc,
                nox: tag.nox,
                luminance: tag.luminance,
                dbaInstant: tag.dbaInstant,
                dbaAvg: tag.dbaAvg,
                dbaPeak: tag.dbaPeak,
                temperatureOffset: 0.0,
                humidityOffset: 0.0,
                pressureOffset: 0.0
            ).any
        }
    }

    private func decodeSensorRecord(
        macId: MACIdentifier,
        record: UserApiSensorRecord?
    ) -> AnyRuuviTagSensorRecord? {
        let decoder = Ruuvi.decoder
        guard let record,
              let rssi = record.rssi,
              let data = record.data,
              let device = decoder.decodeNetwork(
                  uuid: macId.value,
                  rssi: rssi,
                  isConnectable: true,
                  payload: data
              ),
              let tag = device.ruuvi?.tag
        else {
            return nil
        }
        return RuuviTagSensorRecordStruct(
            luid: nil,
            date: record.date,
            source: .ruuviNetwork,
            macId: macId,
            rssi: record.rssi,
            version: tag.version,
            temperature: tag.temperature,
            humidity: tag.humidity,
            pressure: tag.pressure,
            acceleration: tag.acceleration,
            voltage: tag.voltage,
            movementCounter: tag.movementCounter,
            measurementSequenceNumber: tag.measurementSequenceNumber,
            txPower: tag.txPower,
            pm1: tag.pm1,
            pm25: tag.pm25,
            pm4: tag.pm4,
            pm10: tag.pm10,
            co2: tag.co2,
            voc: tag.voc,
            nox: tag.nox,
            luminance: tag.luminance,
            dbaInstant: tag.dbaInstant,
            dbaAvg: tag.dbaAvg,
            dbaPeak: tag.dbaPeak,
            temperatureOffset: 0.0,
            humidityOffset: 0.0,
            pressureOffset: 0.0
        ).any
    }

    @discardableResult
    private func createQueuedRequest(
        from request: Codable,
        additionalData: Data? = nil,
        requestDate: Date = Date(),
        type: RuuviCloudQueuedRequestType,
        uniqueKey: String
    ) -> Future<Bool, RuuviPoolError>? {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(request)
        else {
            return nil
        }
        let request = RuuviCloudQueuedRequestStruct(
            id: nil,
            type: type,
            status: .failed,
            uniqueKey: uniqueKey,
            requestDate: requestDate,
            successDate: nil,
            attempts: 1,
            requestBodyData: data,
            additionalData: additionalData
        )
        return pool?.createQueuedRequest(request)
    }

    private func notifyListener(
        state: RuuviCloudRequestStateType,
        macId: String
    ) {
        NotificationCenter.default.post(
            name: .RuuviCloudRequestStateDidChange,
            object: nil,
            userInfo: [
                RuuviCloudRequestStateKey.macId: macId,
                RuuviCloudRequestStateKey.state: state,
            ]
        )
    }
}

// swiftlint:enable file_length
