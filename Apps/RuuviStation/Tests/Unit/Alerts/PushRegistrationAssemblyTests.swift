import RuuviService
@testable import station
import Swinject
import XCTest

final class PushRegistrationAssemblyTests: XCTestCase {
    func testPushRegistrationServiceOutlivesItsResolvingScreenAndIsShared() throws {
        let resolver = AppAssembly.shared.assembler.resolver
        weak var screenService: RuuviServiceCloudNotificationImpl?
        do {
            let service = try XCTUnwrap(resolver.resolve(RuuviServiceCloudNotification.self)
                as? RuuviServiceCloudNotificationImpl)
            screenService = service
        }

        let appService = try XCTUnwrap(resolver.resolve(RuuviServiceCloudNotification.self)
            as? RuuviServiceCloudNotificationImpl)
        XCTAssertTrue(screenService === appService)
    }
}
