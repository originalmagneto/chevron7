// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import PDFKit
import XCTest
@testable import Chevron7Kit

final class PAdESPageAnnotationTests: XCTestCase {
    func testSharedListPreservesExistingLinkAndBothPageSizes() async throws {
        for beforeBox in [true, false] {
            for entry in ["5 0 R", "[6 0 R]"] {
                let source = fixture(annotations: entry, beforeBox: beforeBox)
                let name = DER.sequence([DER.tlv(0x31, DER.sequence([
                    DER.oid("2.5.4.3"), DER.tlv(0x0C, Data("Test".utf8))
                ]))])
                let certificate = DER.sequence([DER.sequence([DER.integer(42), name])])
                let signer = RawSigner(signatureMethodURI: RawSigner.rsaMethod, isRSA: true) { _ in
                    Data(repeating: 1, count: 256)
                }
                let output = try await PAdESSigner().sign(
                    pdf: source, certificateDER: certificate, signer: signer,
                    includeTimestamp: false, tsaURL: nil,
                    stamp: VisualStampSpec(fullName: "Test", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                                           pageIndex: 1, normalizedRect: .init(x: 0.1, y: 0.1, width: 0.4, height: 0.2)))
                XCTAssertTrue(output.starts(with: source))
                let pdf = try XCTUnwrap(PDFDocument(data: output))
                for index in 0...1 {
                    let page = try XCTUnwrap(pdf.page(at: index))
                    XCTAssertEqual(page.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 595, height: 842))
                    XCTAssertEqual(page.annotations.count, index + 1)
                    XCTAssertEqual(page.annotations.filter { $0.type == "Link" }.count, 1)
                    XCTAssertEqual(page.annotations.filter { $0.widgetFieldType == .signature }.count, index)
                }
            }
        }
    }

    func testVisibleStampRequiresTheWidgetOnTheRequestedPageBeforeSigning() async throws {
        let wrongPage = fixture(annotations: "[6 0 R]", kids: "7 0 R")
        let nested = fixture(annotations: "[6 0 R]", nestedKey: true)
        let ordinary = fixture(annotations: "")
        let clipped = fixture(annotations: "", boxes: "/MediaBox [0 0 595 842] /CropBox [0 0 595 660]")
        let tooSmall = fixture(annotations: "", boxes: "/MediaBox [0 0 80 20]")
        let shifted = fixture(annotations: "", boxes: "/MediaBox [0 0 600 800] /CropBox [40 60 590 780]")
        let moved = CGRect(x: 140, y: 545, width: 238, height: 168)
        let cases: [(Data, Int, CGRect?, Double)] = [
            (wrongPage, 1, nil, 0), (nested, 1, nil, 0), (ordinary, 2, nil, 0),
            (clipped, 1, nil, 0), (tooSmall, 1, nil, 0), (shifted, 1, nil, 0),
            (ordinary, 1, moved, 0), (ordinary, 1, nil, 90)
        ]
        for (pdf, index, explicit, rotation) in cases {
            let signer = RawSigner(signatureMethodURI: RawSigner.rsaMethod, isRSA: true) { _ in
                XCTFail("Signing must not start when the selected page lacks the new widget")
                return Data()
            }
            do {
                _ = try await PAdESSigner().sign(
                    pdf: pdf, certificateDER: Data(), signer: signer, includeTimestamp: false, tsaURL: nil,
                    stamp: VisualStampSpec(fullName: "Test", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                                           pageIndex: index, normalizedRect: .init(x: 0.1, y: 0.1, width: 0.4, height: 0.2),
                                           pdfPageRect: explicit, rotationDegrees: rotation))
                XCTFail("Expected invalid placement to fail")
            } catch PAdESError.signingFailed(let message) {
                XCTAssertTrue(message.contains("vybranej strane"))
            }
        }
    }

    func testEmptyArrayGetsOneWidget() throws {
        let pdf = fixture(annotations: "5 0 R", array: "[]")
        let page = try XCTUnwrap(PDFObjectScanner.catalogDictionary(number: 3, in: pdf))
        let updated = try PAdESPageAnnotations.adding(7, to: page, pageIndex: 0, in: pdf)
        XCTAssertTrue(updated.contains("/Annots [7 0 R ] /MediaBox [0 0 595 842]"))
    }

    func testUnreadableListsNeverFallThroughToNextArray() throws {
        for (reference, body) in [("9 0 R", "[]"), ("5 0 R", "<< >>"), ("5 0 R", "[9 0 R]"),
                                  ("5 0 R", "[null]"), ("5 0 R /Annots []", "[6 0 R]")] {
            let pdf = fixture(annotations: reference, array: body)
            let page = try XCTUnwrap(PDFObjectScanner.catalogDictionary(number: 3, in: pdf))
            XCTAssertThrowsError(try PAdESPageAnnotations.adding(7, to: page, pageIndex: 0, in: pdf))
        }
    }

    func testAmbiguousArrayDefinitionIsRefused() throws {
        var pdf = fixture(annotations: "5 0 R")
        pdf.append(contentsOf: "5 0 obj\n[3 0 R]\nendobj\n".utf8)
        let page = try XCTUnwrap(PDFObjectScanner.catalogDictionary(number: 3, in: pdf))
        XCTAssertThrowsError(try PAdESPageAnnotations.adding(7, to: page, pageIndex: 0, in: pdf))
    }

    private func fixture(annotations: String, beforeBox: Bool = true, array: String = "[6 0 R]",
                         kids: String = "[3 0 R 4 0 R]", nestedKey: Bool = false,
                         boxes: String = "/MediaBox [0 0 595 842]") -> Data {
        let key = nestedKey ? "/Private << /Annots [] >> /Anno#74s" : "/Annots"
        let annots = annotations.isEmpty ? "" : "\(key) \(annotations)"
        let attributes = beforeBox ? "\(annots) \(boxes)" : "\(boxes) \(annots)"
        let page = "<< /Type /Page /Parent 2 0 R \(attributes) /Resources << >> >>"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 2 /Kids \(kids) >>",
            page, page, array,
            "<< /Type /Annot /Subtype /Link /Rect [20 20 50 50] /Border [0 0 0] /Dest [3 0 R /Fit] >>",
            "[3 0 R 4 0 R]"
        ]
        var pdf = Data("%PDF-1.7\n".utf8)
        var xref = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for (index, object) in objects.enumerated() {
            xref += String(format: "%010d 00000 n \n", pdf.count)
            pdf.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let trailer = "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(pdf.count)\n%%EOF\n"
        pdf.append(contentsOf: (xref + trailer).utf8)
        return pdf
    }
}
