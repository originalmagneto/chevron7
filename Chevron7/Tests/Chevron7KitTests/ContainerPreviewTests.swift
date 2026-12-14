// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import PDFKit
import XCTest
@testable import Chevron7Kit

/// Quick Look's view of a container: structure only, and it says it is not a validation.
final class ContainerPreviewTests: XCTestCase {
    /// A container DSS signed for the engine's own tests (sample.pdf, XAdES Baseline B).
    private var signedSample: Data {
        get throws {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
            return try Data(contentsOf: root.appendingPathComponent(
                "engine/src/test/resources/digital/slovensko/autogram/sample_pdf_xades.asice"))
        }
    }

    func testASignedContainerShowsItsFilesSignatureAndPages() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try signedSample))

        XCTAssertEqual(preview.files, [ContainerPreview.File(name: "sample.pdf", size: 11577)])
        XCTAssertEqual(preview.signatures.count, 1)
        let signature = try XCTUnwrap(preview.signatures.first)
        XCTAssertFalse(signature.signer?.isEmpty ?? true)
        XCTAssertEqual(signature.claimedSigningTime, ISO8601DateFormatter().date(from: "2023-10-27T15:50:56Z"))
        XCTAssertFalse(signature.hasSignatureTimestamp)
        XCTAssertEqual(signature.covers, ["sample.pdf"])

        let lines = preview.summaryLines(containerName: "zmluva.asice")
        XCTAssertEqual(lines.first, "Kontajner ASiC-E: zmluva.asice")
        XCTAssertTrue(lines.contains { $0.contains("27. 10. 2023 17:50") && $0.contains("bez časovej pečiatky") }, lines.description)
        XCTAssertTrue(lines.contains("    Pokrýva: sample.pdf"), lines.description)
        XCTAssertTrue(lines.contains { $0.hasPrefix("Neoverené.") }, lines.description)

        let rendered = try XCTUnwrap(PDFDocument(data: preview.renderedPDF(containerName: "zmluva.asice")))
        let inner = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(preview.pdfs.first).data))
        XCTAssertEqual(rendered.pageCount, 1 + inner.pageCount)
        XCTAssertTrue(rendered.page(at: 0)?.string?.contains("Neoverené") == true)
    }

    func testAnUnsignedContainerSaysSoAndAPDFIsNoContainer() throws {
        let container = try ASiCEPackager().package(files: [
            ASiCEPackager.Entry(path: "mimetype", data: Data(ASiCEPackager.asicMimeType.utf8), storeUncompressed: true),
            ASiCEPackager.Entry(path: "príloha.xml", data: Data("<a/>".utf8)),
        ])
        let preview = try XCTUnwrap(ContainerPreview(container: container))
        XCTAssertTrue(preview.signatures.isEmpty)
        XCTAssertTrue(preview.pdfs.isEmpty)
        XCTAssertTrue(preview.summaryLines(containerName: "x.asice").contains("Bez podpisu"))
        XCTAssertEqual(PDFDocument(data: preview.renderedPDF(containerName: "x.asice"))?.pageCount, 1)

        XCTAssertNil(ContainerPreview(container: Data("%PDF-1.7".utf8)))
    }
}
