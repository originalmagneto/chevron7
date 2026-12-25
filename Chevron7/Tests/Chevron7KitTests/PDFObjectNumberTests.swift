// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7Kit

final class PDFObjectNumberTests: XCTestCase {
    func testMaximumCoversEarlierRevisionsAndBinaryStreams() {
        var pdf = Data("%PDF-1.7\n77 0 obj\nstream\n".utf8)
        pdf.append(contentsOf: [0x80, 0xFF, 0xE2])
        pdf.append(Data("27 0 obj\nendstream\nendobj\n%%EOF\n5 0 obj\nendobj".utf8))
        XCTAssertEqual(PDFObjectScanner.maxObjectNumber(in: pdf), 77)
        // The existing scanner deliberately counts every match, even within a stream.
        pdf.append(Data("\n6 0 obj\nstream\n86 0 object\nendstream\nendobj".utf8))
        XCTAssertEqual(PDFObjectScanner.maxObjectNumber(in: pdf), 86)
    }

    func testNonzeroSliceAndShortestMatchAtEitherBoundary() {
        let data = Data("999 0 obj7 0 obj8 0 obj100 0 obj".utf8)
        XCTAssertEqual(PDFObjectScanner.maxObjectNumber(in: data[9..<23]), 8)
        XCTAssertEqual(PDFObjectScanner.maxObjectNumber(in: data[9..<16]), 7)
        for length in 0..<7 {
            XCTAssertEqual(PDFObjectScanner.maxObjectNumber(in: data[9..<(9 + length)]), 1)
        }
    }

    func testSameUnicodeWhitespaceAndNumberRules() {
        for separator in [" ", "\t", "\r\n", "\u{000B}", "\u{000C}", "\u{0085}", "\u{00A0}", "\u{2003}", "\u{2028}"] {
            let pdf = Data("0081\(separator)0\(separator)obj".utf8)
            XCTAssertEqual(PDFObjectScanner.maxObjectNumber(in: pdf), 81)
        }
        let invalid = "8 0 obj ٧91 0 obj 95 1 obj 89 00 obj 99\u{0}0 obj 97 0 ob 92 0 OBJ"
        XCTAssertEqual(PDFObjectScanner.maxObjectNumber(in: Data(invalid.utf8)), 8)
        let overflow = "\(Int.max)0 0 obj\n10 0 obj"
        XCTAssertEqual(PDFObjectScanner.maxObjectNumber(in: Data(overflow.utf8)), 10)
        XCTAssertEqual(PDFObjectScanner.maxObjectNumber(in: Data("\(Int.max) 0 obj".utf8)), Int.max)
    }
}
