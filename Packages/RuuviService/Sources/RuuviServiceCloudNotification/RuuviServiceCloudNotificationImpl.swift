import CryptoKit
import Foundation
import Future
import RuuviCloud
import RuuviCore
import RuuviOntology
import RuuviPool
import RuuviStorage
import RuuviUser
#if SWIFT_PACKAGE
import RuuviCloudApi
import RuuviService
#endif

public final class RuuviServiceCloudNotificationImpl: RuuviServiceCloudNotification {
    private let registerPNToken: (String, String, String?, String?, [String: String]?, String)
        -> Future<Int, RuuviCloudError>
    private let unregisterPNToken: (String?, Int?, String) -> Future<Bool, RuuviCloudError>
    private let listPNTokens: () -> Future<[RuuviCloudPNToken], RuuviCloudError>
    private let ruuviUser: RuuviUser
    private let notificationCenter: NotificationCenter
    private var pnManager: RuuviCorePN
    private let registrationQueue = DispatchQueue(label: "com.ruuvi.station.push-registration")
    private var pendingOperations: [(RuuviServiceCloudNotificationImpl) -> Void] = []
    private var activeRegistration: (token: String, authorization: String)?
    private var registrationGeneration = 0
    private var logoutObserver: NSObjectProtocol?

    public convenience init(
        cloud: RuuviCloud,
        pool _: RuuviPool,
        storage _: RuuviStorage,
        ruuviUser: RuuviUser,
        pnManager: RuuviCorePN
    ) {
        self.init(
            ruuviUser: ruuviUser,
            pnManager: pnManager,
            registerPNToken: cloud.registerPNToken,
            unregisterPNToken: cloud.unregisterPNToken,
            listPNTokens: cloud.listPNTokens
        )
    }

    init(
        ruuviUser: RuuviUser,
        pnManager: RuuviCorePN,
        registerPNToken: @escaping (String, String, String?, String?, [String: String]?, String)
            -> Future<Int, RuuviCloudError>,
        unregisterPNToken: @escaping (String?, Int?, String) -> Future<Bool, RuuviCloudError>,
        listPNTokens: @escaping () -> Future<[RuuviCloudPNToken], RuuviCloudError>,
        notificationCenter: NotificationCenter = .default
    ) {
        self.ruuviUser = ruuviUser
        self.pnManager = pnManager
        self.registerPNToken = registerPNToken
        self.unregisterPNToken = unregisterPNToken
        self.listPNTokens = listPNTokens
        self.notificationCenter = notificationCenter
        logoutObserver = notificationCenter.addObserver(
            forName: .RuuviAuthServiceWillLogout,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearRegistrationOnLogout()
        }
    }

    deinit {
        if let logoutObserver {
            notificationCenter.removeObserver(logoutObserver)
        }
    }

    @discardableResult
    public func set(
        token: String?,
        name: String?,
        data: String?,
        language: Language,
        sound: RuuviAlertSound
    ) -> Future<Int, RuuviServiceError> {
        guard let token, !token.isEmpty else { return Future(error: .pushTokenIsMissing) }
        return enqueueRegistration(name: name, data: data, language: language, sound: sound) { _ in
            token
        }
    }

    @discardableResult
    public func set(
        sound: RuuviAlertSound,
        language: Language,
        deviceName: String?
    ) -> Future<Int, RuuviServiceError> {
        enqueueRegistration(name: deviceName, data: nil, language: language, sound: sound, force: true) {
            $0.fcmToken
        }
    }

    private func enqueueRegistration(
        name: String?,
        data: String?,
        language: Language,
        sound: RuuviAlertSound,
        force: Bool = false,
        token: @escaping (RuuviCorePN) -> String?
    ) -> Future<Int, RuuviServiceError> {
        guard let authorization = currentAuthorization else {
            return Future(error: .ruuviCloud(.notAuthorized))
        }
        return enqueue { service, generation in
            guard service.isCurrentSession(authorization, generation: generation) else {
                return Future(error: .ruuviCloud(.notAuthorized))
            }
            guard let token = token(service.pnManager), !token.isEmpty else {
                return Future(error: .pushTokenIsMissing)
            }
            // Earlier requests may have refreshed the saved registration while this one waited.
            let account = Data(SHA256.hash(data: Data(authorization.utf8))).base64EncodedString()
            if !force, let tokenId = service.freshRegistrationId(
                token: token, account: account, language: language, sound: sound
            ) {
                return Future(value: tokenId)
            }
            let params = [
                RuuviCloudPNTokenRegisterRequestParamsKey.sound.rawValue: sound.rawValue,
                RuuviCloudPNTokenRegisterRequestParamsKey.language.rawValue: language.rawValue,
            ]
            service.activeRegistration = (token, authorization)
            return service.registerPNToken(token, "ios", name, data, params, authorization)
                .observe(on: service.registrationQueue)
                .mapError(RuuviServiceError.ruuviCloud)
                .flatMap { tokenId -> Future<Int, RuuviServiceError> in
                    guard service.isCurrentSession(authorization, generation: generation) else {
                        return Future(error: .ruuviCloud(.notAuthorized))
                    }
                    service.pnManager.fcmTokenId = tokenId
                    service.pnManager.fcmToken = token
                    service.pnManager.fcmTokenAccount = account
                    service.pnManager.fcmTokenLanguage = language.rawValue
                    service.pnManager.fcmTokenSound = sound.rawValue
                    service.pnManager.fcmTokenLastRefreshed = Date()
                    return Future(value: tokenId)
                }
        }
    }

    private var currentAuthorization: String? {
        guard ruuviUser.isAuthorized else { return nil }
        return ruuviUser.apiKey
    }

    private func isCurrentSession(_ authorization: String, generation: Int) -> Bool {
        generation == registrationGeneration && authorization == currentAuthorization
    }

    private func enqueue<Value>(
        _ start: @escaping (RuuviServiceCloudNotificationImpl, Int) -> Future<Value, RuuviServiceError>
    ) -> Future<Value, RuuviServiceError> {
        let promise = Promise<Value, RuuviServiceError>()
        registrationQueue.async {
            let generation = self.registrationGeneration
            self.pendingOperations.append { service in
                start(service, generation).on(success: { value in
                    service.finishOperation()
                    promise.succeed(value: value)
                }, failure: { error in
                    service.finishOperation()
                    promise.fail(error: error)
                })
            }
            if self.pendingOperations.count == 1 {
                self.pendingOperations[0](self)
            }
        }
        return promise.future
    }

    private func finishOperation() {
        registrationQueue.async {
            self.activeRegistration = nil
            self.pendingOperations.removeFirst()
            self.pendingOperations.first?(self)
        }
    }

    private func clearRegistrationOnLogout() {
        registrationQueue.sync {
            registrationGeneration += 1
            pnManager.fcmToken = nil
            pnManager.fcmTokenId = nil
            pnManager.fcmTokenAccount = nil
            pnManager.fcmTokenLanguage = nil
            pnManager.fcmTokenSound = nil
            pnManager.fcmTokenLastRefreshed = nil
        }
    }

    private func freshRegistrationId(
        token: String,
        account: String,
        language: Language,
        sound: RuuviAlertSound
    ) -> Int? {
        guard token == pnManager.fcmToken,
              account == pnManager.fcmTokenAccount,
              language.rawValue == pnManager.fcmTokenLanguage,
              sound.rawValue == pnManager.fcmTokenSound,
              let lastRefreshed = pnManager.fcmTokenLastRefreshed,
              (lastRefreshed.numberOfDaysFromNow() ?? 0) <= 7
        else { return nil }
        return pnManager.fcmTokenId
    }

    @discardableResult
    public func register(
        token: String,
        type: String,
        name: String?,
        data: String?,
        params: [String: String]?
    ) -> Future<Int, RuuviServiceError> {
        guard let authorization = currentAuthorization else {
            return Future(error: .ruuviCloud(.notAuthorized))
        }
        return enqueue { service, generation in
            guard service.isCurrentSession(authorization, generation: generation) else {
                return Future(error: .ruuviCloud(.notAuthorized))
            }
            service.activeRegistration = (token, authorization)
            return service.registerPNToken(token, type, name, data, params, authorization)
                .mapError(RuuviServiceError.ruuviCloud)
        }
    }

    @discardableResult
    public func unregister(
        token: String?,
        tokenId: Int?
    ) -> Future<Bool, RuuviServiceError> {
        guard let authorization = currentAuthorization else {
            return Future(error: .ruuviCloud(.notAuthorized))
        }
        let requestedToken = token?.isEmpty == false ? token : nil
        let tokenToRemove = tokenId == nil ? requestedToken ?? currentToken(for: authorization) : requestedToken
        guard tokenToRemove?.isEmpty == false || tokenId != nil else { return Future(value: false) }
        // The request may start after logout has cleared the account's credentials.
        return enqueue { service, _ in
            service.unregisterPNToken(tokenToRemove, tokenId, authorization).mapError(RuuviServiceError.ruuviCloud)
        }
    }

    private func currentToken(for authorization: String) -> String? {
        registrationQueue.sync {
            if let activeRegistration, activeRegistration.authorization == authorization {
                return activeRegistration.token
            }
            return pnManager.fcmToken
        }
    }

    @discardableResult
    public func listTokens() -> Future<[RuuviCloudPNToken], RuuviServiceError> {
        listPNTokens().mapError(RuuviServiceError.ruuviCloud)
    }
}

extension Date {
    func numberOfDaysFromNow() -> Int? {
        let numberOfDays = Calendar.current.dateComponents([.day], from: self, to: Date())
        return numberOfDays.day
    }
}
