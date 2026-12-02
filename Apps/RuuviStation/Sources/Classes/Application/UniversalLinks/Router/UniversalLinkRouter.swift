import LightRoute
import UIKit
import RuuviLocal

enum UniversalLinkSensorCardResult {
    case opened
    /// The target sensor is still loading or navigation is temporarily blocked.
    case deferred
}

protocol UniversalLinkRouter {
    func openSignInVerify(with code: String, from transitionHandler: TransitionHandler)
    func openSensorCard(
        with macId: String,
        settings: RuuviLocalSettings,
        from transitionHandler: TransitionHandler
    )
    func openSensorCard(
        for link: UniversalLinkSensorCard,
        from transitionHandler: TransitionHandler
    ) -> UniversalLinkSensorCardResult
}
