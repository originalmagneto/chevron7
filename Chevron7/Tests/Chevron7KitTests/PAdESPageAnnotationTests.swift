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
                let output = try await signed(source, stamp: stamp())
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

    func testPlacementUsesTheVisiblePageAndPrefersExplicitCropLocalCoordinates() async throws {
        let shifted = "/MediaBox [0 0 600 800] /CropBox [40 60 590 780]"
        let matching = CGRect(x: 55, y: 504, width: 220, height: 144)
        let moved = CGRect(x: 140.25, y: 250.5, width: 172.5, height: 63.75)
        let expected = CGRect(x: 95, y: 564, width: 220, height: 144)
        let cases: [(String, CGRect?, Double, CGRect)] = [
            (shifted, nil, 0, expected),
            (shifted, matching, 0, expected),
            (shifted, CGRect(x: 502, y: 688, width: 48, height: 32), 0,
             CGRect(x: 542, y: 748, width: 48, height: 32)),
            (shifted, moved, 0, CGRect(x: 180.25, y: 310.5, width: 172.5, height: 63.75)),
            (shifted + " /Rotate 90", matching, 360, expected),
            ("/MediaBox [0 0 600 800] /CropBox [-50 -30 550 720]", matching, 0, matching),
            ("/MediaBox [-100 -200 500 700] /CropBox [-60 -100 490 620]", nil, 0,
             CGRect(x: -5, y: 404, width: 220, height: 144))
        ]
        for (boxes, explicit, angle, bounds) in cases {
            let source = fixture(annotations: "[6 0 R]", boxes: boxes)
            let output = try await signed(source, stamp: stamp(explicit: explicit, rotation: angle))
            XCTAssertTrue(output.starts(with: source))
            let pdf = try XCTUnwrap(PDFDocument(data: output))
            XCTAssertEqual(pdf.page(at: 0)?.annotations.count, 1)
            let page = try XCTUnwrap(pdf.page(at: 1))
            XCTAssertEqual(page.annotations.count, 2)
            let widget = try XCTUnwrap(page.annotations.first { $0.widgetFieldType == .signature })
            XCTAssertEqual(widget.bounds, bounds, boxes)
        }
    }

    func testDraftCheckRejectsAValidWidgetAtAnotherPlacement() async throws {
        let source = fixture(annotations: "")
        let requested = stamp(explicit: CGRect(x: 55, y: 504, width: 220, height: 144))
        let output = try await signed(source, stamp: requested)
        let start = try XCTUnwrap(PAdESSigner.indexOf(output, ascii: "/Contents <")) + "/Contents ".utf8.count
        let end = start + PAdESSigner.contentsHexCapacity + 2
        let range = [0, start, end, output.count - end]
        try PAdESPageAnnotations.checkPlacement(of: requested, byteRange: range, in: output)
        let moved = stamp(explicit: CGRect(x: 56, y: 504, width: 220, height: 144))
        XCTAssertThrowsError(try PAdESPageAnnotations.checkPlacement(of: moved, byteRange: range, in: output))
    }

    func testVisibleStampRequiresTheWidgetOnTheRequestedPageBeforeSigning() async throws {
        let wrongPage = fixture(annotations: "[6 0 R]", kids: "7 0 R")
        let nested = fixture(annotations: "[6 0 R]", nestedKey: true)
        let ordinary = fixture(annotations: "")
        let tooSmall = fixture(annotations: "", boxes: "/MediaBox [0 0 80 20]")
        let shifted = fixture(annotations: "", boxes: "/MediaBox [0 0 600 800] /CropBox [40 60 590 780]")
        let cases: [(Data, VisualStampSpec)] = [
            (wrongPage, stamp()), (nested, stamp()), (ordinary, stamp(index: 2)),
            (tooSmall, stamp()), (ordinary, stamp(rotation: 90)), (ordinary, stamp(rotation: -35)),
            (ordinary, stamp(explicit: .zero)), (ordinary, stamp(explicit: .null)),
            (ordinary, stamp(explicit: CGRect(x: 10, y: 10, width: -90, height: 40))),
            (ordinary, stamp(explicit: CGRect(x: 10, y: 10, width: 80, height: 15))),
            (shifted, stamp(explicit: CGRect(x: 400, y: 20, width: 160, height: 60))),
            (shifted, stamp(explicit: CGRect(x: -1, y: 20, width: 160, height: 60))),
            (ordinary, stamp(relative: .zero)),
            (ordinary, stamp(relative: .init(x: .nan, y: 0.1, width: 0.4, height: 0.2)))
        ]
        for (pdf, request) in cases {
            let signer = RawSigner(signatureMethodURI: RawSigner.rsaMethod, isRSA: true) { _ in
                XCTFail("Signing must not start when the selected page lacks the new widget")
                return Data()
            }
            do {
                _ = try await PAdESSigner().sign(
                    pdf: pdf, certificateDER: Data(), signer: signer, includeTimestamp: false, tsaURL: nil,
                    stamp: request)
                XCTFail("Expected invalid placement to fail")
            } catch PAdESError.signingFailed(let message) {
                XCTAssertTrue(message.contains("vybranej strane"))
            }
        }
    }

    private func stamp(index: Int = 1, explicit: CGRect? = nil, rotation: Double = 0,
                       relative: NormalizedRect = .init(x: 0.1, y: 0.1, width: 0.4, height: 0.2)) -> VisualStampSpec {
        VisualStampSpec(fullName: "Test", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                        pageIndex: index, normalizedRect: relative, artwork: .nameAndTime, pdfPageRect: explicit, rotationDegrees: rotation)
    }

    private func signed(_ source: Data, stamp: VisualStampSpec) async throws -> Data {
        let name = DER.sequence([DER.tlv(0x31, DER.sequence([
            DER.oid("2.5.4.3"), DER.tlv(0x0C, Data("Test".utf8))
        ]))])
        let certificate = DER.sequence([DER.sequence([DER.integer(42), name])])
        let signer = RawSigner(signatureMethodURI: RawSigner.rsaMethod, isRSA: true) { _ in
            Data(repeating: 1, count: 256)
        }
        return try await PAdESSigner().sign(pdf: source, certificateDER: certificate, signer: signer,
                                           includeTimestamp: false, tsaURL: nil, stamp: stamp)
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
