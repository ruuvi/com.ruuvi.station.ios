@testable import RuuviLocalization
import XCTest

final class RuuviLocalizationTests: XCTestCase {
    func testStringsFollowProfileLanguageChanges() {
        defer { RuuviLocalization.useProfileLanguage(nil) }

        RuuviLocalization.useProfileLanguage("en")
        XCTAssertEqual(RuuviLocalization.Settings.Language.Dialog.title, "Select language")

        RuuviLocalization.useProfileLanguage("fi")
        XCTAssertEqual(RuuviLocalization.Settings.Language.Dialog.title, "Valitse kieli")
        XCTAssertEqual(RuuviLocalization.Settings.Language.Dialog.title(Locale(identifier: "en")), "Select language")
    }
}
