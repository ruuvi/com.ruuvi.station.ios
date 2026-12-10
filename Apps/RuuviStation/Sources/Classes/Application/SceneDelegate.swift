import RuuviAnalytics
import RuuviLocal
import RuuviLocalization
import RuuviService
import RuuviUser
import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private var appRouter: AppRouter?
    private var languageObservers: [NSObjectProtocol] = []
    private let deviceClockSnackbar = SnackbarPresenter(duration: 8)
    private var deviceClockCheckTask: Task<Void, Never>?

    private var appDelegate: AppDelegate? {
        UIApplication.shared.delegate as? AppDelegate
    }

    deinit {
        languageObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func scene(
        _ scene: UIScene,
        willConnectTo _: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let resolver = AppAssembly.shared.assembler.resolver
        let settings = appDelegate?.settings ?? resolver.resolve(RuuviLocalSettings.self)

        beginMeasurementFreshnessSession()

        let window = UIWindow(windowScene: windowScene)
        window.overrideUserInterfaceStyle = settings?.theme.uiInterfaceStyle ?? .unspecified
        self.window = window
        installRootController()
        window.makeKeyAndVisible()

        languageObservers.forEach(NotificationCenter.default.removeObserver)
        let center = NotificationCenter.default
        languageObservers = [
            center.addObserver(forName: .LanguageDidChange, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    self?.applyProfileLanguage()
                }
            },
            center.addObserver(forName: .RuuviAuthServiceDidLogout, object: nil, queue: .main) { [weak self] _ in
                self?.resetProfileLanguage()
            },
        ]
        handleConnectionOptions(connectionOptions)
    }

    func sceneWillEnterForeground(_: UIScene) {
        beginMeasurementFreshnessSession()
        appDelegate?.appStateService.applicationWillEnterForeground(UIApplication.shared)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        appDelegate?.resetNotificationsBadge()
        appDelegate?.appStateService.applicationDidBecomeActive(UIApplication.shared)
        appDelegate?.refreshPushRegistration()
        checkDeviceClock(in: scene)
    }

    func sceneWillResignActive(_: UIScene) {
        appDelegate?.appStateService.applicationWillResignActive(UIApplication.shared)
    }

    func sceneDidEnterBackground(_: UIScene) {
        deviceClockCheckTask?.cancel()
        deviceClockCheckTask = nil
        deviceClockSnackbar.dismiss(animated: false)
        appDelegate?.appStateService.applicationDidEnterBackground(UIApplication.shared)
    }

    func scene(_: UIScene, continue userActivity: NSUserActivity) {
        handle(userActivity: userActivity)
    }

    func scene(_: UIScene, openURLContexts urlContexts: Set<UIOpenURLContext>) {
        guard let url = urlContexts.first?.url else { return }
        handle(url: url)
    }
}

extension SceneDelegate {
    /// The warning is app-wide, so it is hosted on the window. The top-most screen can be
    /// narrower than the window (the side menu), which would squeeze the message into it.
    func showDeviceClockWarning() {
        guard let window else { return }
        deviceClockSnackbar.show(
            message: RuuviLocalization.deviceTimeSetManually,
            in: window,
            accessibilityIdentifier: "device-clock-warning"
        )
    }
}

private extension SceneDelegate {
    func installRootController() {
        let resolver = AppAssembly.shared.assembler.resolver
        let router = AppRouter()
        router.settings = appDelegate?.settings ?? resolver.resolve(RuuviLocalSettings.self)
        router.ruuviAnalytics = resolver.resolve(RuuviAnalytics.self)
        window?.rootViewController = router.viewController
        appRouter = router
    }

    func applyProfileLanguage() {
        let resolver = AppAssembly.shared.assembler.resolver
        let user = resolver.resolve(RuuviUser.self)
        let code = user?.isAuthorized == true ? appDelegate?.settings.cloudProfileLanguageCode : nil
        RuuviLocalization.useProfileLanguage(code)
        installRootController()
    }

    func resetProfileLanguage() {
        RuuviLocalization.useProfileLanguage(nil)
        guard let delegate = appDelegate, delegate.settings.language != delegate.deviceAppLanguage else { return }
        delegate.settings.language = delegate.deviceAppLanguage
    }

    func checkDeviceClock(in scene: UIScene) {
        guard deviceClockCheckTask == nil else { return }
        deviceClockCheckTask = Task { [weak self, weak scene] in
            guard await DeviceClockCheck.isClockSkewed(), !Task.isCancelled,
                  let self, scene?.activationState == .foregroundActive else { return }
            showDeviceClockWarning()
        }
    }

    func beginMeasurementFreshnessSession() {
        let user = AppAssembly.shared.assembler.resolver.resolve(RuuviUser.self)
        MeasurementFreshnessGate.shared.beginForegroundSession(expectingCloudSync: user?.isAuthorized == true)
        TimestampUpdateService.shared.refresh()
    }

    func handleConnectionOptions(_ connectionOptions: UIScene.ConnectionOptions) {
        if let userActivity = connectionOptions.userActivities.first(
            where: { $0.activityType == NSUserActivityTypeBrowsingWeb }
        ) {
            handle(userActivity: userActivity)
        }

        if let url = connectionOptions.urlContexts.first?.url {
            handle(url: url)
        }
    }

    func handle(userActivity: NSUserActivity) {
        guard userActivity.activityType == NSUserActivityTypeBrowsingWeb,
              let url = userActivity.webpageURL
        else {
            return
        }

        appDelegate?.appStateService.applicationDidOpenWithUniversalLink(
            UIApplication.shared,
            url: url
        )
    }

    func handle(url: URL) {
        guard let appDelegate else { return }
        let sensorId = appDelegate.widgetSensorIdentifier(from: url)
        appDelegate.openSelectedCard(for: sensorId, application: UIApplication.shared)
    }
}
