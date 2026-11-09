import RuuviAnalytics
import RuuviLocal
import RuuviLocalization
import RuuviUser
import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private var appRouter: AppRouter?
    private let deviceClockSnackbar = SnackbarPresenter(duration: 8)
    private var deviceClockCheckTask: Task<Void, Never>?

    private var appDelegate: AppDelegate? {
        UIApplication.shared.delegate as? AppDelegate
    }

    func scene(
        _ scene: UIScene,
        willConnectTo _: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        applyPreferredMinimumSize(to: windowScene)

        let resolver = AppAssembly.shared.assembler.resolver
        let settings = appDelegate?.settings ?? resolver.resolve(RuuviLocalSettings.self)

        beginMeasurementFreshnessSession()

        let appRouter = AppRouter()
        appRouter.settings = settings
        appRouter.ruuviAnalytics = resolver.resolve(RuuviAnalytics.self)

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = appRouter.viewController
        window.overrideUserInterfaceStyle = settings?.theme.uiInterfaceStyle ?? .unspecified
        window.makeKeyAndVisible()
        observeHingeForOrientationLock(on: window)

        self.window = window
        self.appRouter = appRouter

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

    /// Asks for windows no narrower than the narrowest iPhone layout without Display Zoom (375 pt),
    /// where the app resizes (iPadOS 27 windows, TN3192). It is only a preference: rotation and the
    /// system can still make the scene narrower, and iPhone SE with Display Zoom is 320 pt wide, so
    /// every screen still has to work below it. No height minimum. A full-screen scene (iPhone,
    /// full-screen iPad) is not affected.
    func applyPreferredMinimumSize(to windowScene: UIWindowScene) {
        windowScene.sizeRestrictions?.minimumSize.width = 375
    }

    /// iPhone Duo: lifts the onboarding / sign in portrait lock while the device is open (inner
    /// display), so the app fills the display instead of showing as a portrait box. Devices without
    /// a hinge (every iPhone and iPad) report a `nil` hinge, so nothing changes there.
    func observeHingeForOrientationLock(on window: UIWindow) {
        guard #available(iOS 27.1, *) else { return }
        window.addInteraction(UIHingeInteraction { _, update in
            guard let hinge = update.hinge else {
                AppUtility.updateFoldableDevice(hasHinge: false, isOpen: false)
                return
            }
            AppUtility.updateFoldableDevice(
                hasHinge: true,
                isOpen: hinge.status == .partiallyOpen || hinge.status == .fullyOpen
            )
        })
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
