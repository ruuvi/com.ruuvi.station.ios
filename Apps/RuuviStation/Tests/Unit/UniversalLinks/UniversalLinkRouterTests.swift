@testable import station
import UIKit
import XCTest

@MainActor
final class UniversalLinkRouterTests: XCTestCase {
    func testMissingSensorReleasesOnePromptWhenTheLinkExpires() throws {
        let pending = UniversalLinkPendingSensorCard()
        let link = try XCTUnwrap(UniversalLinkSensorCard(percentEncodedPath: "/dashboard/AA:BB:CC:DD:EE:FF"))
        let now = Date()
        pending.set(link, now: now)
        let recheck = expectation(description: "Recheck the latest profile")
        XCTAssertTrue(pending.deferIfPending { XCTFail("A later recheck supersedes this one") })
        XCTAssertTrue(pending.deferIfPending { recheck.fulfill() })
        XCTAssertEqual(pending.current(now: now.addingTimeInterval(9)), link)
        XCTAssertNil(pending.current(now: now.addingTimeInterval(UniversalLinkPendingSensorCard.lifetime)))
        pending.clear()
        wait(for: [recheck], timeout: 1)
        XCTAssertFalse(pending.deferIfPending { XCTFail("There is no link left") })
    }

    func testRouterDefersWithoutADashboard() throws {
        let link = try XCTUnwrap(UniversalLinkSensorCard(percentEncodedPath: "/dashboard/AA:BB:CC:DD:EE:FF"))

        XCTAssertEqual(UniversalLinkRouterImpl().openSensorCard(for: link, from: UIViewController()), .deferred)
    }

    func testProtectedPresentationBlocksNavigationUntilDismissalIsSafe() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let dashboard = UIViewController()
        let navigation = UINavigationController(rootViewController: dashboard)
        let card = TestCardViewController()
        let visible = expectation(description: "Card is in the window")
        card.onFirstAppearance = { visible.fulfill() }
        navigation.pushViewController(card, animated: false)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        wait(for: [visible], timeout: 2)
        XCTAssertTrue(card.view.window === window)

        let modal = UIViewController()
        let delegate = DismissalDelegate()
        let presented = expectation(description: "Card presents a protected operation")
        card.present(modal, animated: false) { presented.fulfill() }
        wait(for: [presented], timeout: 2)
        let controller = try XCTUnwrap(modal.presentationController)
        controller.delegate = delegate

        let router = UniversalLinkRouterImpl()
        XCTAssertFalse(router.canReturnToDashboard(dashboard))
        XCTAssertTrue(navigation.topViewController === card)
        XCTAssertTrue(card.presentedViewController === modal)
        delegate.allowsDismissal = true
        XCTAssertNil(navigation.transitionCoordinator)
        XCTAssertFalse(modal.isBeingPresented)
        XCTAssertTrue(router.canReturnToDashboard(dashboard))
        modal.isModalInPresentation = true
        XCTAssertFalse(router.canReturnToDashboard(dashboard))
        card.dismiss(animated: false)
    }
}

private final class TestCardViewController: UIViewController {
    var onFirstAppearance: (() -> Void)?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onFirstAppearance?()
        onFirstAppearance = nil
    }
}

private final class DismissalDelegate: NSObject, UIAdaptivePresentationControllerDelegate {
    var allowsDismissal = false

    func presentationControllerShouldDismiss(_: UIPresentationController) -> Bool {
        allowsDismissal
    }
}
