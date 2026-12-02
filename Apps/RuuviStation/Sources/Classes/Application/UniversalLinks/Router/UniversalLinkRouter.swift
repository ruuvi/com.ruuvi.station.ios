import LightRoute
import UIKit
import RuuviLocal

enum UniversalLinkSensorCardResult {
    case opened
    case sensorNotFound
    /// The dashboard is not on screen yet, or it has no sensors yet.
    case sensorsNotLoaded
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
