import RuuviLocalization
import RuuviOntology
import RuuviPresenters
import UIKit

@MainActor
final class ProfileLanguagePrompt {
    private let defaults: UserDefaults
    private let openURL: @MainActor (URL) -> Void
    private let shownKey = "RuuviStation.shownProfileLanguageMismatch"
    private weak var dialog: RuuviDialogViewController?
    private var currentMismatch: String?

    init(
        defaults: UserDefaults = .standard,
        openURL: @escaping @MainActor (URL) -> Void = { UIApplication.shared.open($0) }
    ) {
        self.defaults = defaults
        self.openURL = openURL
    }

    func presentIfNeeded(profile: Language?, device: Language, from presenter: UIViewController) {
        guard let profile, profile != device else {
            reset()
            return
        }

        let mismatch = "\(device.rawValue)-\(profile.rawValue)"
        if let previous = defaults.string(forKey: shownKey) {
            guard previous != mismatch else { return }
            defaults.removeObject(forKey: shownKey)
        }
        guard presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed else { return }

        if let dialog, presenter.presentedViewController === dialog {
            guard currentMismatch != mismatch else { return }
            currentMismatch = mismatch
            if dialog.isBeingDismissed {
                // A sync can finish during the dismissal animation. Retry only the latest pair.
                dialog.onDismiss = { [weak self, weak presenter] in
                    DispatchQueue.main.async {
                        guard let self, let presenter, self.currentMismatch == mismatch else { return }
                        self.presentIfNeeded(profile: profile, device: device, from: presenter)
                    }
                }
            } else {
                dialog.configure(configuration(profile: profile, device: device))
            }
            return
        }

        guard presenter.presentedViewController == nil else { return }
        let dialog = RuuviDialogViewController(configuration: configuration(profile: profile, device: device))
        self.dialog = dialog
        currentMismatch = mismatch
        dialog.onSecondaryAction = { [weak self, weak dialog] in
            self?.acknowledge(dialog, openSettings: false)
        }
        dialog.onPrimaryAction = { [weak self, weak dialog] in
            self?.acknowledge(dialog, openSettings: true)
        }
        presenter.present(dialog, animated: true)
    }

    private func acknowledge(_ dialog: RuuviDialogViewController?, openSettings: Bool) {
        guard let dialog, self.dialog === dialog, let currentMismatch,
              dialog.presentingViewController != nil, !dialog.isBeingDismissed else { return }
        defaults.set(currentMismatch, forKey: shownKey)
        dialog.dismiss(animated: true) { [openURL] in
            guard openSettings, let url = URL(string: UIApplication.openSettingsURLString) else { return }
            openURL(url)
        }
    }

    private func configuration(profile: Language, device: Language) -> RuuviDialogConfiguration {
        let locale = Locale(identifier: device.rawValue)
        let profileName = locale.localizedString(forLanguageCode: profile.rawValue) ?? profile.name
        let deviceName = locale.localizedString(forLanguageCode: device.rawValue) ?? device.name
        let strings = RuuviLocalization.Settings.Language.ProfileMismatch.self
        return RuuviDialogConfiguration(
            title: strings.title(locale),
            message: strings.message(profileName, deviceName, locale),
            primaryActionTitle: strings.change(locale),
            secondaryActionTitle: strings.keep(deviceName, locale)
        )
    }

    func reset() {
        defaults.removeObject(forKey: shownKey)
        currentMismatch = nil
        dialog?.dismiss(animated: false)
        dialog = nil
    }
}
