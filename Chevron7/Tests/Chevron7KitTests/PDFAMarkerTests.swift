// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation
import XCTest

final class PDFAMarkerTests: XCTestCase {
    private let validator = PDFAValidator()

    /// Synthetic structural markers with an image-like stream and a nonzero slice index.
    private func document(
        xmp: String = #"pdfaid:part="2" pdfaid:conformance="B""#,
        intent: String = "/OutputIntent /GTS_PDFA1 /DestOutputProfile",
        extra: String = ""
    ) -> Data {
        var file = Data("skip%PDF-1.7\nstream\n".utf8)
        file.append(Data(repeating: 0xff, count: 16_384))
        file.append(Data("\nendstream\n\(xmp)\n\(intent)\n\(extra)\nstartxref\n20\n%%EOF".utf8))
        return file.dropFirst(4)
    }

    func testBinaryPDFPreservesMarkerVariantsAndPDFBoxFallback() {
        let cases = [
            document(),
            document(xmp: "<pdfaid:part>2</pdfaid:part><pdfaid:conformance>B</pdfaid:conformance>",
                     intent: "/OutputIntent /GTS_PDFA2 /ICCBased"),
            document(xmp: "pdfaid:part {2} pdfaid:conformance {B}",
                     intent: "/OutputIntents /Metadata <pdf:Producer>Autogram PDFBox</pdf:Producer>"),
            document(extra: "/EmbeddedFiles /AF"),
            document(extra: "/EmbeddedFile /AFRelationship /Data")
        ]
        for data in cases {
            XCTAssertEqual(data.startIndex, 4)
            XCTAssertEqual(validator.validate(data), .valid)
        }
    }

    func testAllWarningsStayInOrderWithEitherEncryptionMarker() {
        for marker in ["/Filter /Standard", "/Encrypt"] {
            let result = validator.validate(document(extra: "/EmbeddedFile /JavaScript \(marker)"))
            XCTAssertFalse(result.isValid)
            let expected = ["zašifrovaný", "JavaScript", "asociáciu /AF", "/AFRelationship"]
            XCTAssertEqual(result.issues.count, expected.count)
            for (issue, token) in zip(result.issues, expected) {
                XCTAssertTrue(issue.contains(token), issue)
            }
        }
    }

    func testAdjacentUnicodeAndCustomConformanceRetainStringMatching() {
        // The combining accent belongs to the final character, so the first token isn't a match.
        XCTAssertEqual(validator.validate(document(extra: "/JavaScript\u{301}")), .valid)
        XCTAssertFalse(validator.validate(document(extra: "/JavaScript\u{301} /JavaScript")).isValid)
        XCTAssertEqual(validator.validate(document(extra: "\u{600}/Encrypt")), .valid)
        let data = document(xmp: "pdfaid:part {3} pdfaid:conformance {A\u{301}}")
        XCTAssertEqual(validator.validate(data, expectedPart: 3, expectedConformance: "Á"), .valid)
        XCTAssertFalse(validator.validate(data).isValid)
    }
}
