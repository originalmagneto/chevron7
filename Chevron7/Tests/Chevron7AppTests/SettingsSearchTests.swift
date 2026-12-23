// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import XCTest
@testable import Chevron7App

final class SettingsSearchTests: XCTestCase {
    private func search(_ query: String) -> [SettingsSection] {
        SettingsSection.search(query, in: SettingsSection.allCases)
    }

    func testEverydayAndTechnicalWordsFindTheirSection() {
        let expected: [(String, SettingsSection)] = [
            ("TSA", .timestamp), ("grafické podpisy", .signatures), ("parafa", .signatures), ("PDF/A", .pdfa),
            ("pdfa", .pdfa), ("formát", .documentChoices), ("asice", .finder), ("občiansky", .phone), ("QR", .phoneApps),
            ("zabudnúť iphone", .nearbyPhone), ("kôš", .portalCopies), ("prompt", .detectionModel),
            ("sak", .profile), ("heslo", .ezzkAccount), ("disig", .clientValidation), ("testovacia", .ezzkEnvironment),
            ("trénovanie", .detection), ("icloud", .sharedDocuments), ("verzia", .updates), ("codex", .assistant)]
        for (query, section) in expected { XCTAssertTrue(search(query).contains(section), query) }
    }

    func testCaseDiacriticsAndSpacingDoNotMatter() {
        XCTAssertEqual(search("  OBCIANSKY "), search("občiansky"))
        XCTAssertFalse(search("OBCIANSKY").isEmpty)
    }

    func testEveryWordMustMatchAndTitlesComeFirst() {
        XCTAssertEqual(search("účet ezzk"), [.ezzkAccount])
        XCTAssertEqual(search("safari").first, .safari)
        XCTAssertEqual(search("nezmysel"), [])
        XCTAssertEqual(search("   "), [])
    }

    func testEveryTitleFindsItsOwnSection() {
        for section in SettingsSection.allCases { XCTAssertTrue(search(section.title).contains(section), section.title) }
    }

    func testSearchLeavesOutWhatIsNotShown() {
        let before = ZakoRegime.recordFirstFrom.addingTimeInterval(-1)
        let hidden = SettingsSection.available(nearbyPhone: false, otherCopies: false, now: ZakoRegime.recordFirstFrom)
        XCTAssertEqual(Set(SettingsSection.allCases).subtracting(hidden), [.nearbyPhone, .otherCopies, .recordFirst])
        XCTAssertEqual(SettingsSection.available(nearbyPhone: true, otherCopies: true, now: before),
                       SettingsSection.allCases)
    }

    func testALinkToASectionOpensItsPane() {
        XCTAssertEqual(SettingsTarget(section: .clientValidation).pane, .conversion)
        XCTAssertEqual(SettingsTarget(pane: .mobile).section, nil)
        XCTAssertNotEqual(SettingsFocus(.safari), SettingsFocus(.safari), "A repeated link must scroll again.")
    }
}
