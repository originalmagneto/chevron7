// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class XMLTextTests: XCTestCase {
    func testEscapesMarkupAndDoubleQuotes() {
        XCTAssertEqual(XMLText.escape("Zmluva \"A\" & <B>"), "Zmluva &quot;A&quot; &amp; &lt;B&gt;")
    }

    func testEscapesAmpersandOnceInEntityLookingText() {
        XCTAssertEqual(XMLText.escape("&amp;"), "&amp;amp;")
    }

    func testLeavesApostropheAndNonASCIIAlone() {
        XCTAssertEqual(XMLText.escape("O'Brien Ľudovít Štúr"), "O'Brien Ľudovít Štúr")
    }

    func testEmptyString() {
        XCTAssertEqual(XMLText.escape(""), "")
    }
}
