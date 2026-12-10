@testable import station
@testable import RuuviService
import RuuviCloud
import RuuviLocal
import RuuviOntology
import RuuviPresenters
import UIKit
import XCTest

@MainActor
final class ProfileLanguagePromptTests: XCTestCase {
    private let suite = "ProfileLanguagePromptTests.\(UUID().uuidString)"
    private let presenter = UIViewController()
    private var window: UIWindow!
    private var prompt: ProfileLanguagePrompt!
    private var openedURLs: [URL] = []
    private var animationsEnabled = true

    override func setUpWithError() throws {
        try super.setUpWithError()
        animationsEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        prompt = makePrompt()
    }

    override func tearDown() {
        presenter.dismiss(animated: false)
        window?.isHidden = true
        window = nil
        UserDefaults.standard.removePersistentDomain(forName: suite)
        UIView.setAnimationsEnabled(animationsEnabled)
        super.tearDown()
    }

    func testOnlyMismatchedProfilePromptsAndChangeOpensAppSettings() throws {
        show(nil)
        show(Language(localeTag: "en-US"))
        XCTAssertNil(presenter.presentedViewController)

        show(Language(localeTag: "de-DE"))
        let dialog = try XCTUnwrap(presenter.presentedViewController as? RuuviDialogViewController)
        XCTAssertTrue(openedURLs.isEmpty)
        dialog.onPrimaryAction?()
        settle()
        XCTAssertNil(presenter.presentedViewController)
        XCTAssertEqual(openedURLs.map(\.absoluteString), [UIApplication.openSettingsURLString])
        show(.german)
        XCTAssertNil(presenter.presentedViewController)
    }

    func testDialogUsesAppLanguageAndOffersToKeepIt() throws {
        let text = try dialogText(profile: .english, device: .german)
        XCTAssertTrue(text.contains("Profilsprache geändert"))
        XCTAssertTrue(text.contains { $0.contains("Deutsch") && $0.contains("Englisch") })
        XCTAssertTrue(text.contains("Ändern"))
        XCTAssertTrue(text.contains("Deutsch beibehalten"))
    }

    func testProfileLocaleExtensionsAndInvalidValues() {
        XCTAssertEqual(Language(localeTag: "fi-FI-u-nu-latn-x-private"), .finnish)
        XCTAssertEqual(Language(localeTag: "sv-SE-x-a-b-c"), .swedish)
        XCTAssertEqual(Language(localeTag: "PL_pl@calendar=gregorian"), .polish)
        XCTAssertEqual(Language(localeTag: "de__PHONEBOOK"), .german)
        for code in ["de-DE-u", "fi-u-x-private", "fr--FR", "sv@calendar=", "fi;q=1"] {
            XCTAssertNil(Language(localeTag: code), code)
        }
    }

    func testUnsupportedProfileDoesNotPresentEnglishOrLeaveAStaleDialog() {
        let settings = RuuviLocalFactoryUserDefaults().createLocalSettings()
        let original = settings.cloudProfileLanguageCode
        defer { settings.cloudProfileLanguageCode = original }

        let setting = RuuviCloudApiSetting.profileLanguageCode
        setting.apply(value: "de-DE-u-nu-latn", to: settings)
        XCTAssertEqual(settings.cloudProfileLanguageCode, "de")
        show(Language(localeTag: settings.cloudProfileLanguageCode))
        XCTAssertTrue(presenter.presentedViewController is RuuviDialogViewController)
        XCTAssertTrue(setting.apply(value: "es-MX", to: settings))
        XCTAssertEqual(setting.localValue(from: settings), "es-MX")
        let unsupported = Language(localeTag: settings.cloudProfileLanguageCode)
        XCTAssertNil(unsupported)
        show(unsupported)
        XCTAssertNil(presenter.presentedViewController)
    }

    func testBackgroundSyncRejectsStaleLanguageAndNotifiesMainQueueOnlyOnChange() {
        let settings = RuuviLocalFactoryUserDefaults().createLocalSettings()
        let original = settings.cloudProfileLanguageCode
        defer { settings.cloudProfileLanguageCode = original }
        settings.cloudProfileLanguageCode = "fi"

        let changed = expectation(description: "One profile language change on main")
        changed.assertForOverFulfill = true
        let observer = NotificationCenter.default.addObserver(
            forName: .CloudProfileLanguageDidChange, object: nil, queue: .main
        ) { _ in
            XCTAssertTrue(Thread.isMainThread)
            changed.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let finished = expectation(description: "Background update completed")
        var staleRejected = false
        var sameValueAccepted = false
        var changedAccepted = false
        DispatchQueue.global(qos: .utility).async {
            let syncSettings = RuuviLocalFactoryUserDefaults().createLocalSettings()
            staleRejected = syncSettings.setCloudProfileLanguageCode("de", ifCurrent: "en") == false
            sameValueAccepted = syncSettings.setCloudProfileLanguageCode("fi", ifCurrent: "fi")
            changedAccepted = syncSettings.setCloudProfileLanguageCode("sv", ifCurrent: "fi")
            finished.fulfill()
        }
        wait(for: [changed, finished], timeout: 3)
        XCTAssertTrue(staleRejected)
        XCTAssertTrue(sameValueAccepted)
        XCTAssertTrue(changedAccepted)
        XCTAssertEqual(settings.cloudProfileLanguageCode, "sv")
    }

    func testFreshEnglishSignInWithFinnishProfileKeepsAppAndCloudLanguagesSeparate() throws {
        let settings = RuuviLocalFactoryUserDefaults().createLocalSettings()
        let originalProfile = settings.cloudProfileLanguageCode
        let originalLanguage = settings.language
        defer {
            settings.cloudProfileLanguageCode = originalProfile
            if settings.language != originalLanguage { settings.language = originalLanguage }
        }
        settings.cloudProfileLanguageCode = nil
        if settings.language != .english { settings.language = .english }

        presenter.present(UIViewController(), animated: false)
        settle()
        let setting = RuuviCloudApiSetting.profileLanguageCode
        let synced = expectation(forNotification: .CloudProfileLanguageDidChange, object: nil)
        XCTAssertTrue(setting.apply(value: "fi-FI", to: settings))
        wait(for: [synced], timeout: 1)
        XCTAssertEqual(settings.language, .english)
        let profile = try XCTUnwrap(Language(localeTag: settings.cloudProfileLanguageCode))
        show(profile)
        XCTAssertFalse(presenter.presentedViewController is RuuviDialogViewController)
        presenter.dismiss(animated: false)
        settle()

        let text = try dialogText(profile: profile, device: settings.language)
        XCTAssertTrue(text.contains("Profile language updated"))
        XCTAssertTrue(text.contains {
            $0.contains("profile language is Finnish") && $0.contains("app language is English")
        })
        XCTAssertTrue(text.contains("Change"))
        XCTAssertTrue(text.contains("Keep English"))
        try keep()

        prompt = makePrompt()
        XCTAssertFalse(setting.apply(value: "fi", to: settings))
        show(profile)
        XCTAssertNil(presenter.presentedViewController)
        XCTAssertEqual(settings.language, .english)
        XCTAssertEqual(setting.localValue(from: settings), "fi")
        XCTAssertTrue(openedURLs.isEmpty)
    }

    private func dialogText(profile: Language, device: Language) throws -> [String] {
        prompt.presentIfNeeded(profile: profile, device: device, from: presenter)
        settle()

        let dialog = try XCTUnwrap(presenter.presentedViewController as? RuuviDialogViewController)
        func labels(in view: UIView) -> [String] {
            if let label = view as? UILabel, let text = label.text { return [text] }
            return view.subviews.flatMap { labels(in: $0) }
        }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Profile language prompt (\(device.rawValue))"
        attachment.lifetime = .keepAlways
        add(attachment)
        return labels(in: dialog.view)
    }

    func testKeepPersistsUntilProfileChangesOrLanguagesMatch() throws {
        show(.german)
        try keep()
        prompt = makePrompt()
        show(.german)
        XCTAssertNil(presenter.presentedViewController)
        show(.finnish)
        try keep()
        show(.english)
        show(.finnish)
        try keep()
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testVisibleDialogUpdatesAndKeepAppliesToTheLatestProfile() throws {
        show(.finnish)
        let original = try XCTUnwrap(presenter.presentedViewController as? RuuviDialogViewController)
        let text = try dialogText(profile: .german, device: .english)
        XCTAssertTrue(presenter.presentedViewController === original)
        XCTAssertTrue(text.contains { $0.contains("profile language is German") })
        XCTAssertFalse(text.contains { $0.contains("Finnish") })
        try keep()

        prompt = makePrompt()
        show(.german)
        XCTAssertNil(presenter.presentedViewController)
        show(.finnish)
        try keep()
    }

    func testExternalDismissalDoesNotRecordAChoice() throws {
        show(.finnish)
        let original = try XCTUnwrap(presenter.presentedViewController as? RuuviDialogViewController)
        presenter.dismiss(animated: false)
        settle()
        original.onPrimaryAction?()
        XCTAssertTrue(openedURLs.isEmpty)

        prompt = makePrompt()
        show(.finnish)
        try keep()
    }

    func testReturningToAnEarlierProfileWhilePromptIsVisibleShowsItAgain() throws {
        show(.german)
        try keep()
        show(.finnish)
        let text = try dialogText(profile: .german, device: .english)
        XCTAssertTrue(text.contains { $0.contains("profile language is German") })
        show(.english)
        XCTAssertNil(presenter.presentedViewController)
    }

    func testLogoutClearsPromptAndNextSignInCanShowItAgain() throws {
        show(.german)
        XCTAssertNotNil(presenter.presentedViewController)
        prompt.reset()
        settle()
        XCTAssertNil(presenter.presentedViewController)
        show(.german)
        try keep()
    }

    func testBusyPresenterDoesNotConsumePrompt() throws {
        let modal = UIViewController()
        presenter.present(modal, animated: false)
        show(.german)
        XCTAssertTrue(presenter.presentedViewController === modal)
        modal.dismiss(animated: false)
        settle()
        show(.german)
        try keep()
    }

    private func makePrompt() -> ProfileLanguagePrompt {
        ProfileLanguagePrompt(defaults: UserDefaults(suiteName: suite)!) { [weak self] url in
            self?.openedURLs.append(url)
        }
    }

    private func show(_ profile: Language?) {
        prompt.presentIfNeeded(profile: profile, device: .english, from: presenter)
        settle()
    }

    private func keep() throws {
        let dialog = try XCTUnwrap(presenter.presentedViewController as? RuuviDialogViewController)
        dialog.onSecondaryAction?()
        settle()
        XCTAssertNil(presenter.presentedViewController)
    }

    private func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
}
