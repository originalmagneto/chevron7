// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Chevron7Kit

final class HexStringTests: XCTestCase {
    func testEncodesLowercaseWithLeadingZeros() {
        XCTAssertEqual(Data([0x00, 0x0f, 0xa0, 0xff]).hexEncoded(), "000fa0ff")
    }

    func testMatchesFormatSpecifierForEveryByte() {
        let all = (0...255).map { UInt8($0) }
        XCTAssertEqual(all.hexEncoded(), all.map { String(format: "%02x", $0) }.joined())
    }

    func testUppercaseOption() {
        XCTAssertEqual(Data([0x0a, 0xbc]).hexEncoded(uppercase: true), "0ABC")
    }

    func testEmptyInput() {
        XCTAssertEqual(Data().hexEncoded(), "")
    }
}
