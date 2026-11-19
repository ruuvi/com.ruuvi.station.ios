import BTKit
import Foundation
import Future
import RuuviCloud
import RuuviOntology

/// https://docs.ruuvi.com/communication/ruuvi-network/backends/serverless/user-api
public protocol RuuviCloudApi {
    var historyCacheEnvironment: String? { get }
    @available(iOS 15.0, macOS 12.0, *)
    func loadHistoryPage(_ query: CloudHistoryPageQuery, authorization: String) async throws -> CloudHistoryPage

    @available(iOS 15.0, macOS 12.0, *)
    func loadGraph(_ query: CloudGraphQuery, authorization: String) async throws -> CloudGraphResponse

    func register(
        _ requestModel: RuuviCloudApiRegisterRequest
    ) -> Future<RuuviCloudApiRegisterResponse, RuuviCloudApiError>

    func verify(
        _ requestModel: RuuviCloudApiVerifyRequest
    ) -> Future<RuuviCloudApiVerifyResponse, RuuviCloudApiError>

    func deleteAccount(
        _ requestModel: RuuviCloudApiAccountDeleteRequest,
        authorization: String
    ) -> Future<RuuviCloudApiAccountDeleteResponse, RuuviCloudApiError>

    func registerPNToken(
        _ requestModel: RuuviCloudPNTokenRegisterRequest,
        authorization: String
    ) -> Future<RuuviCloudPNTokenRegisterResponse, RuuviCloudApiError>

    func unregisterPNToken(
        _ requestModel: RuuviCloudPNTokenUnregisterRequest,
        authorization: String?
    ) -> Future<RuuviCloudPNTokenUnregisterResponse, RuuviCloudApiError>

    func listPNTokens(
        _ requestModel: RuuviCloudPNTokenListRequest,
        authorization: String
    ) -> Future<RuuviCloudPNTokenListResponse, RuuviCloudApiError>

    func claim(
        _ requestModel: RuuviCloudApiClaimRequest,
        authorization: String
    ) -> Future<RuuviCloudApiClaimResponse, RuuviCloudApiError>

    func contest(
        _ requestModel: RuuviCloudApiContestRequest,
        authorization: String
    ) -> Future<RuuviCloudApiContestResponse, RuuviCloudApiError>

    func unclaim(
        _ requestModel: RuuviCloudApiUnclaimRequest,
        authorization: String
    ) -> Future<RuuviCloudApiUnclaimResponse, RuuviCloudApiError>

    func share(
        _ requestModel: RuuviCloudApiShareRequest,
        authorization: String
    ) -> Future<RuuviCloudApiShareResponse, RuuviCloudApiError>

    func unshare(
        _ requestModel: RuuviCloudApiShareRequest,
        authorization: String
    ) -> Future<RuuviCloudApiUnshareResponse, RuuviCloudApiError>

    func sensors(
        _ requestModel: RuuviCloudApiGetSensorsRequest,
        authorization: String
    ) -> Future<RuuviCloudApiGetSensorsResponse, RuuviCloudApiError>

    func owner(
        _ requestModel: RuuviCloudApiGetSensorsRequest,
        authorization: String
    ) -> Future<RuuviCloudAPICheckOwnerResponse, RuuviCloudApiError>

    func sensorsDense(
        _ requestModel: RuuviCloudApiGetSensorsDenseRequest,
        authorization: String
    ) -> Future<RuuviCloudApiGetSensorsDenseResponse, RuuviCloudApiError>

    func user(
        authorization: String
    ) -> Future<RuuviCloudApiUserResponse, RuuviCloudApiError>

    func getSensorData(
        _ requestModel: RuuviCloudApiGetSensorRequest,
        authorization: String
    ) -> Future<RuuviCloudApiGetSensorResponse, RuuviCloudApiError>

    func update(
        _ requestModel: RuuviCloudApiSensorUpdateRequest,
        authorization: String
    ) -> Future<RuuviCloudApiSensorUpdateResponse, RuuviCloudApiError>

    func uploadImage(
        _ requestModel: RuuviCloudApiSensorImageUploadRequest,
        imageData: Data,
        authorization: String,
        uploadProgress: ((Double) -> Void)?
    ) -> Future<RuuviCloudApiSensorImageUploadResponse, RuuviCloudApiError>

    func resetImage(
        _ requestModel: RuuviCloudApiSensorImageUploadRequest,
        authorization: String
    ) -> Future<RuuviCloudApiSensorImageResetResponse, RuuviCloudApiError>

    func getSettings(
        _ requestModel: RuuviCloudApiGetSettingsRequest,
        authorization: String
    ) -> Future<RuuviCloudApiGetSettingsResponse, RuuviCloudApiError>

    func postSetting(
        _ requestModel: RuuviCloudApiPostSettingRequest,
        authorization: String
    ) -> Future<RuuviCloudApiPostSettingResponse, RuuviCloudApiError>

    func getMarketingConsent(
        authorization: String
    ) -> Future<RuuviCloudMarketingConsent, RuuviCloudApiError>

    func setMarketingConsent(
        _ requestModel: RuuviCloudApiSetMarketingConsentRequest,
        authorization: String
    ) -> Future<RuuviCloudMarketingConsent, RuuviCloudApiError>

    func postSensorSettings(
        _ requestModel: RuuviCloudApiPostSensorSettingsRequest,
        authorization: String
    ) -> Future<RuuviCloudApiPostSensorSettingsResponse, RuuviCloudApiError>

    func postAlert(
        _ requestModel: RuuviCloudApiPostAlertRequest,
        authorization: String
    ) -> Future<RuuviCloudApiPostAlertResponse, RuuviCloudApiError>

    func getAlerts(
        _ requestModel: RuuviCloudApiGetAlertsRequest,
        authorization: String
    ) -> Future<RuuviCloudApiGetAlertsResponse, RuuviCloudApiError>
}

public protocol RuuviCloudApiFactory {
    func create(baseUrl: URL) -> RuuviCloudApi
}

public extension RuuviCloudApi {
    var historyCacheEnvironment: String? { nil }
    @available(iOS 15.0, macOS 12.0, *)
    func loadHistoryPage(_ query: CloudHistoryPageQuery, authorization: String) async throws -> CloudHistoryPage {
        throw CloudGraphError.unavailable
    }

    @available(iOS 15.0, macOS 12.0, *)
    func loadGraph(_ query: CloudGraphQuery, authorization: String) async throws -> CloudGraphResponse {
        throw CloudGraphError.unavailable
    }
}
