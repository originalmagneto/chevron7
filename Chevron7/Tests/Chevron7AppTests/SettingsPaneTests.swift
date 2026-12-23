// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7App

final class SettingsPaneTests: XCTestCase {
    func testSidebarOrder() {
        XCTAssertEqual(SettingsPane.allCases.map(\.title), [
            "Podpisovanie", "Zaručená konverzia", "iPhone a mobil",
            "Safari, Chrome a Finder", "Asistenti AI", "Všeobecné"])
    }

    func testEveryPaneStoredByAnEarlierVersionStillOpens() {
        let expected: [String: SettingsPane] = [
            "profile": .conversion, "ezzk": .conversion, "ai": .conversion, "signing": .signing,
            "mobile": .mobile, "browserFinder": .browserFinder, "assistants": .assistants, "general": .general]
        for (stored, pane) in expected {
            XCTAssertEqual(SettingsPane.initial(stored: stored), pane, stored)
        }
        for pane in SettingsPane.allCases { XCTAssertEqual(SettingsPane.initial(stored: pane.rawValue), pane) }
    }

    func testFirstOpenAndUnknownPaneShowSigning() {
        XCTAssertEqual(SettingsPane.initial(stored: ""), .signing)
        XCTAssertEqual(SettingsPane.initial(stored: "unknown"), .signing)
    }

    func testAnotherCopyOfTheAppOpensItsPaneFirst() {
        XCTAssertEqual(SettingsPane.initial(stored: "conversion", hasOtherAppCopies: true), .browserFinder)
    }
}
