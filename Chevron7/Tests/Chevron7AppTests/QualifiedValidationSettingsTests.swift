// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import XCTest
@testable import Chevron7App

@MainActor
final class QualifiedValidationSettingsTests: XCTestCase {
    /// The link in a conversion must never lead to a group that is hidden.
    func testGroupIsNotUnderDetails() {
        XCTAssertFalse(SettingsSection.clientValidation.isDetail)
        XCTAssertEqual(SettingsSection.clientValidation.pane, .conversion)
    }

    func testFooterNamesTheDecreeAndTheProviders() {
        XCTAssertTrue(QualifiedValidationSection.footer.contains("§ 3 ods. 4 vyhlášky č. 70/2021 Z. z."))
        XCTAssertTrue(QualifiedValidationSection.footer.contains("NFQES"))
    }
}
