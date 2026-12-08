import Foundation
import Future
import RuuviCloud
import RuuviCore
import RuuviOntology
@testable import RuuviService
import RuuviUser
import XCTest

final class PushRegistrationTests: XCTestCase {
    func testSoundChangeWaitsForInitialTokenRegistration() throws {
        let startup = RegistrationRequest(sound: .systemDefault)
        let update = RegistrationRequest(sound: .ruuviSpeak, canStart: { startup.response.future.result != nil })
        let fixture = RegistrationFixture([startup, update])

        let initial = fixture.setToken()
        wait(for: [startup.received], timeout: 2)
        let soundChange = fixture.service.set(sound: .ruuviSpeak, language: .english, deviceName: nil)

        startup.response.succeed(value: 1)
        wait(for: [update.received], timeout: 2)
        update.response.succeed(value: 2)

        XCTAssertEqual(try awaitResult(initial).get(), 1)
        XCTAssertEqual(try awaitResult(soundChange).get(), 2)
        XCTAssertEqual(fixture.pnManager.fcmTokenSound, RuuviAlertSound.ruuviSpeak.rawValue)
    }

    func testQueuedMatchingRegistrationCompletesWithCachedID() throws {
        let startup = RegistrationRequest(sound: .systemDefault)
        let fixture = RegistrationFixture([startup])

        let initial = fixture.setToken()
        wait(for: [startup.received], timeout: 2)
        let duplicate = fixture.setToken()
        startup.response.succeed(value: 42)

        XCTAssertEqual(try awaitResult(initial).get(), 42)
        XCTAssertEqual(try awaitResult(duplicate).get(), 42)
    }

    func testExplicitSoundSelectionIsSentEvenWhenItMatchesTheReceipt() throws {
        let initial = RegistrationRequest(sound: .systemDefault)
        let update = RegistrationRequest(sound: .systemDefault)
        let fixture = RegistrationFixture([initial, update])
        try registerInitialToken(using: fixture, through: initial)

        let soundChange = fixture.service.set(sound: .systemDefault, language: .english, deviceName: nil)
        wait(for: [update.received], timeout: 2)
        update.response.succeed(value: 2)

        XCTAssertEqual(try awaitResult(soundChange).get(), 2)
    }

    func testFailedSoundChangeIsRetriedWithTheSameTokenAndLanguage() throws {
        let initial = RegistrationRequest(sound: .systemDefault)
        let failed = RegistrationRequest(sound: .ruuviSpeak)
        let retry = RegistrationRequest(sound: .ruuviSpeak)
        let fixture = RegistrationFixture([initial, failed, retry])
        try registerInitialToken(using: fixture, through: initial)

        let soundChange = fixture.service.set(sound: .ruuviSpeak, language: .english, deviceName: nil)
        wait(for: [failed.received], timeout: 2)
        failed.response.fail(error: .api(.connection))
        guard case .failure(.ruuviCloud(.api(.connection))) = try awaitResult(soundChange) else {
            return XCTFail("Expected the failed sound update to report the cloud error")
        }
        XCTAssertEqual(fixture.pnManager.fcmTokenSound, RuuviAlertSound.systemDefault.rawValue)

        let refresh = fixture.setToken(sound: .ruuviSpeak)
        wait(for: [retry.received], timeout: 2)
        retry.response.succeed(value: 2)
        XCTAssertEqual(try awaitResult(refresh).get(), 2)
        XCTAssertEqual(fixture.pnManager.fcmTokenSound, RuuviAlertSound.ruuviSpeak.rawValue)
    }

    func testFailedLanguageRefreshIsRetriedWithTheSameTokenAndSound() throws {
        let initial = RegistrationRequest(sound: .systemDefault)
        let failed = RegistrationRequest(sound: .systemDefault, language: .finnish)
        let retry = RegistrationRequest(sound: .systemDefault, language: .finnish)
        let fixture = RegistrationFixture([initial, failed, retry])
        try registerInitialToken(using: fixture, through: initial)

        let languageChange = fixture.setToken(language: .finnish)
        wait(for: [failed.received], timeout: 2)
        failed.response.fail(error: .api(.connection))
        guard case .failure(.ruuviCloud(.api(.connection))) = try awaitResult(languageChange) else {
            return XCTFail("Expected the failed language update to report the cloud error")
        }
        XCTAssertEqual(fixture.pnManager.fcmTokenLanguage, Language.english.rawValue)

        let refresh = fixture.setToken(language: .finnish)
        wait(for: [retry.received], timeout: 2)
        retry.response.succeed(value: 2)
        XCTAssertEqual(try awaitResult(refresh).get(), 2)
        XCTAssertEqual(fixture.pnManager.fcmTokenLanguage, Language.finnish.rawValue)
    }

    func testMatchingTokenAndPreferencesStillRegisterForADifferentAccount() throws {
        let firstAccount = RegistrationRequest(sound: .systemDefault)
        let nextAccount = RegistrationRequest(sound: .systemDefault, authorization: "other-test-credential")
        let fixture = RegistrationFixture([firstAccount, nextAccount])
        try registerInitialToken(using: fixture, through: firstAccount)
        let previousAccount = try XCTUnwrap(fixture.pnManager.fcmTokenAccount)

        // Simulate an account change with a receipt still persisted from the previous account.
        fixture.user.email = "other@example.com"
        fixture.user.login(apiKey: "other-test-credential")
        let refresh = fixture.setToken()
        wait(for: [nextAccount.received], timeout: 2)
        nextAccount.response.succeed(value: 2)

        XCTAssertEqual(try awaitResult(refresh).get(), 2)
        XCTAssertNotEqual(fixture.pnManager.fcmTokenAccount, previousAccount)
    }

    func testLogoutUnregistersOldAccountBeforeRegisteringNewAccountEvenWhenUnregisterFails() throws {
        let initial = RegistrationRequest(sound: .systemDefault)
        let inFlight = RegistrationRequest(sound: .ruuviSpeak)
        let unregisterResponse = Promise<Bool, RuuviCloudError>()
        let nextAccount = RegistrationRequest(
            sound: .systemDefault,
            authorization: "other-test-credential",
            canStart: { unregisterResponse.future.result != nil }
        )
        let unregisterReceived = expectation(description: "Cloud receives unregister for the old account")
        let fixture = RegistrationFixture([initial, inFlight, nextAccount]) { token, _, authorization in
            XCTAssertEqual(token, "firebase-token")
            XCTAssertEqual(authorization, "test-credential")
            XCTAssertNotNil(inFlight.response.future.result)
            unregisterReceived.fulfill()
            return unregisterResponse.future
        }
        try registerInitialToken(using: fixture, through: initial)

        let soundChange = fixture.service.set(sound: .ruuviSpeak, language: .english, deviceName: nil)
        wait(for: [inFlight.received], timeout: 2)
        let pending = fixture.setToken(sound: .ruuviSpeak)
        let unregister = fixture.service.unregister(token: fixture.pnManager.fcmToken, tokenId: nil)
        fixture.notificationCenter.post(name: .RuuviAuthServiceWillLogout, object: nil)
        fixture.user.logout()
        fixture.user.email = "other@example.com"
        fixture.user.login(apiKey: "other-test-credential")
        let refresh = fixture.setToken()
        inFlight.response.succeed(value: 2)

        guard case .failure(.ruuviCloud(.notAuthorized)) = try awaitResult(soundChange) else {
            return XCTFail("Expected the registration from the expired session to fail")
        }
        guard case .failure(.ruuviCloud(.notAuthorized)) = try awaitResult(pending) else {
            return XCTFail("Expected the queued registration from the expired session to fail")
        }
        XCTAssertNil(fixture.pnManager.fcmToken)
        XCTAssertNil(fixture.pnManager.fcmTokenId)
        XCTAssertNil(fixture.pnManager.fcmTokenLanguage)
        XCTAssertNil(fixture.pnManager.fcmTokenSound)
        XCTAssertNil(fixture.pnManager.fcmTokenAccount)
        XCTAssertNil(fixture.pnManager.fcmTokenLastRefreshed)

        wait(for: [unregisterReceived], timeout: 2)
        unregisterResponse.fail(error: .api(.connection))
        guard case .failure(.ruuviCloud(.api(.connection))) = try awaitResult(unregister) else {
            return XCTFail("Expected the old account's unregister to report the cloud error")
        }
        wait(for: [nextAccount.received], timeout: 2)
        nextAccount.response.succeed(value: 3)
        XCTAssertEqual(try awaitResult(refresh).get(), 3)
        XCTAssertEqual(fixture.pnManager.fcmTokenId, 3)
    }

    func testLogoutCanUnregisterTheInitialInFlightTokenBeforeAReceiptExists() throws {
        try assertLogoutUnregistersInFlightToken(cachedToken: nil)
    }

    func testLogoutPrefersTheInFlightTokenOverAnOlderCachedToken() throws {
        try assertLogoutUnregistersInFlightToken(cachedToken: "previous-firebase-token")
    }

    func testUnauthorizedAndMissingTokenCallsBothComplete() throws {
        let fixture = RegistrationFixture([])
        fixture.user.logout()
        guard case .failure(.ruuviCloud(.notAuthorized)) = try awaitResult(fixture.setToken()) else {
            return XCTFail("Expected unauthorized registration to complete with an error")
        }

        fixture.user.login(apiKey: "test-credential")
        guard case .failure(.pushTokenIsMissing) = try awaitResult(fixture.setToken(token: nil)) else {
            return XCTFail("Expected registration without a token to complete with an error")
        }
    }

    private func assertLogoutUnregistersInFlightToken(cachedToken: String?) throws {
        let initial = RegistrationRequest(sound: .systemDefault)
        let fixture = RegistrationFixture([initial]) { token, tokenId, authorization in
            XCTAssertEqual(token, "firebase-token")
            XCTAssertNil(tokenId)
            XCTAssertEqual(authorization, "test-credential")
            XCTAssertNotNil(initial.response.future.result)
            return Future(value: true)
        }
        fixture.pnManager.fcmToken = cachedToken
        let startup = fixture.setToken()
        wait(for: [initial.received], timeout: 2)
        XCTAssertEqual(fixture.pnManager.fcmToken, cachedToken)

        let unregister = fixture.service.unregister(token: nil, tokenId: nil)
        fixture.notificationCenter.post(name: .RuuviAuthServiceWillLogout, object: nil)
        fixture.user.logout()
        initial.response.succeed(value: 1)

        guard case .failure(.ruuviCloud(.notAuthorized)) = try awaitResult(startup) else {
            return XCTFail("Expected the registration from the expired session to fail")
        }
        XCTAssertTrue(try awaitResult(unregister).get())
        XCTAssertNil(fixture.pnManager.fcmToken)
    }

    private func registerInitialToken(using fixture: RegistrationFixture, through request: RegistrationRequest) throws {
        let initial = fixture.setToken()
        wait(for: [request.received], timeout: 2)
        request.response.succeed(value: 1)
        XCTAssertEqual(try awaitResult(initial).get(), 1)
    }

    private func awaitResult<Value, Failure>(
        _ future: Future<Value, Failure>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> Result<Value, Failure> {
        let completed = expectation(description: "Registration completes")
        future.on(completion: { completed.fulfill() })
        wait(for: [completed], timeout: 2)
        return try XCTUnwrap(future.result, file: file, line: line)
    }
}

private final class RegistrationRequest {
    let received = XCTestExpectation(description: "Cloud receives registration")
    let response = Promise<Int, RuuviCloudError>()
    let sound: RuuviAlertSound
    let language: Language
    let authorization: String
    let canStart: () -> Bool

    init(
        sound: RuuviAlertSound,
        language: Language = .english,
        authorization: String = "test-credential",
        canStart: @escaping () -> Bool = { true }
    ) {
        self.sound = sound
        self.language = language
        self.authorization = authorization
        self.canStart = canStart
    }
}

private final class RegistrationTransport {
    private let lock = NSLock()
    private var requests: ArraySlice<RegistrationRequest>

    init(_ requests: [RegistrationRequest]) {
        self.requests = requests[...]
    }

    // swiftlint:disable:next function_parameter_count
    func register(
        _ token: String,
        _ type: String,
        _: String?,
        _: String?,
        _ params: [String: String]?,
        _ authorization: String
    ) -> Future<Int, RuuviCloudError> {
        lock.lock()
        let request = requests.popFirst()
        lock.unlock()
        guard let request else {
            XCTFail("Unexpected cloud registration")
            return Future(error: .api(.connection))
        }
        XCTAssertTrue(request.canStart(), "The previous request must settle first")
        XCTAssertEqual(token, "firebase-token")
        XCTAssertEqual(type, "ios")
        XCTAssertEqual(params?[RuuviCloudPNTokenRegisterRequestParamsKey.language.rawValue], request.language.rawValue)
        XCTAssertEqual(params?[RuuviCloudPNTokenRegisterRequestParamsKey.sound.rawValue], request.sound.rawValue)
        XCTAssertEqual(authorization, request.authorization)
        request.received.fulfill()
        return request.response.future
    }
}

private struct RegistrationFixture {
    let user = RegistrationUser()
    let pnManager = RegistrationPNManager()
    let notificationCenter = NotificationCenter()
    let service: RuuviServiceCloudNotificationImpl

    init(
        _ requests: [RegistrationRequest],
        unregister: @escaping (String?, Int?, String) -> Future<Bool, RuuviCloudError> = { _, _, _ in
            XCTFail("Unexpected cloud unregister")
            return Future(error: .api(.connection))
        }
    ) {
        let transport = RegistrationTransport(requests)
        service = RuuviServiceCloudNotificationImpl(
            ruuviUser: user,
            pnManager: pnManager,
            registerPNToken: transport.register,
            unregisterPNToken: unregister,
            listPNTokens: { Future(value: []) },
            notificationCenter: notificationCenter
        )
    }

    func setToken(
        token: String? = "firebase-token",
        language: Language = .english,
        sound: RuuviAlertSound = .systemDefault
    ) -> Future<Int, RuuviServiceError> {
        service.set(token: token, name: nil, data: nil, language: language, sound: sound)
    }
}

private final class RegistrationPNManager: RuuviCorePN {
    var pnTokenData: Data?
    var fcmToken: String?
    var fcmTokenId: Int?
    var fcmTokenLanguage: String?
    var fcmTokenSound: String?
    var fcmTokenAccount: String?
    var fcmTokenLastRefreshed: Date?

    func registerForRemoteNotifications() {}

    func getRemoteNotificationsAuthorizationStatus(completion: @escaping (PNAuthorizationStatus) -> Void) {
        completion(.authorized)
    }
}

private final class RegistrationUser: RuuviUser {
    private(set) var apiKey: String? = "test-credential"
    var email: String? = "owner@example.com"
    var isAuthorized: Bool { apiKey != nil }

    func login(apiKey: String) { self.apiKey = apiKey }

    func logout() { apiKey = nil }
}
