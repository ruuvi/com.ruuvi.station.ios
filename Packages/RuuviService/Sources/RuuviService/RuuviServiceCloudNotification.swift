import Foundation
import Future
import RuuviOntology

public protocol RuuviServiceCloudNotification {
    /// Returns the new registration ID or the cached ID if the registration is up to date.
    @discardableResult
    func set(
        token: String?,
        name: String?,
        data: String?,
        language: Language,
        sound: RuuviAlertSound
    ) -> Future<Int, RuuviServiceError>

    @discardableResult
    func set(
        sound: RuuviAlertSound,
        language: Language,
        deviceName: String?
    ) -> Future<Int, RuuviServiceError>

    @discardableResult
    func register(
        token: String,
        type: String,
        name: String?,
        data: String?,
        params: [String: String]?
    ) -> Future<Int, RuuviServiceError>

    /// Unregisters the current device when no token or ID is provided.
    @discardableResult
    func unregister(
        token: String?,
        tokenId: Int?
    ) -> Future<Bool, RuuviServiceError>

    @discardableResult
    func listTokens() -> Future<[RuuviCloudPNToken], RuuviServiceError>
}
