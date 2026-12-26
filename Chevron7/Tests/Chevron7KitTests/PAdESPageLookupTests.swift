// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class PAdESPageLookupTests: XCTestCase {
    func testSiblingLookupsMatchIndividualSearchesAcrossRevisionsAndMissingObjects() {
        let data = Data("""
        0 0 obj << /Marker /Zero >> endobj
        3 0 obj << /Marker /Old >> endobj
        4 0 obj << /Marker /Four >> endobj
        3 0 obj << /Marker /New >> endobj
        13 0 obj << /Marker /Longer >> endobj
        003 0 obj << /Marker /Padded >> endobj
        3 1 obj << /Marker /OtherGeneration >> endobj
        \(Int.max) 0 obj << /Marker /Max >> endobj
        \(Int.max)3 0 obj << /Marker /Overflow >> endobj
        6 0 obj << /Marker /OldSix >> endobj
        6 0 obj null endobj
        """.utf8)
        let numbers = [4, 3, 99, 0, 6, 3, Int.max]
        var lookup = PDFObjectScanner.SiblingLookup(indexing: numbers, in: data)
        for number in numbers {
            XCTAssertEqual(lookup.dictionary(number: number),
                           PDFObjectScanner.catalogDictionary(number: number, in: data), "Object \(number)")
        }
    }

    func testNestedPageTreeKeepsSiblingOrderAndCountFallback() {
        let catalog = "<< /Type /Catalog /Pages 2 0 R >>"
        func pages(count: String) -> [Int?] {
            let data = Data("""
            2 0 obj << /Kids [3 0 R 4 0 R 99 0 R 5 0 R 5 0 R 6 0 R 7 0 R] >> endobj
            3 0 obj << /Type /Page >> endobj
            4 0 obj << /Type /Page >> endobj
            5 0 obj << /Type /Page >> endobj
            6 0 obj << /Type /Page >> endobj
            7 0 obj << /Type /Page >> endobj
            8 0 obj << /Type /Page >> endobj
            9 0 obj << /Type /Page >> endobj
            6 0 obj << /Type /Pages /Count \(count) /Kids [8 0 R 9 0 R] >> endobj
            16 0 obj << /Type /Page >> endobj
            """.utf8)
            return (0..<8).map { PAdESSigner.pageObjectNumber(for: $0, catalog: catalog, in: data) }
        }
        XCTAssertEqual(pages(count: "2 0 R"), [3, 4, 5, 5, 8, 9, 7, nil])
        // The existing resolver uses a one-page fallback for non-reference counts.
        XCTAssertEqual(pages(count: "2"), [3, 4, 5, 5, 8, 7, nil, nil])
    }

    func testLastPageInWideTreeWithReverseObjectOrder() {
        let numbers = Array(3...502)
        let kids = numbers.map { "\($0) 0 R" }.joined(separator: " ")
        let objects = numbers.reversed().map { "\($0) 0 obj << /Type /Page >> endobj" }
        let data = Data(("2 0 obj << /Kids [\(kids)] >> endobj\n" + objects.joined(separator: "\n")).utf8)
        let catalog = "<< /Pages 2 0 R >>"
        for index in [0, 1, 4, 250, 499] {
            XCTAssertEqual(PAdESSigner.pageObjectNumber(for: index, catalog: catalog, in: data), numbers[index])
        }
        XCTAssertNil(PAdESSigner.pageObjectNumber(for: 500, catalog: catalog, in: data))
    }
}
