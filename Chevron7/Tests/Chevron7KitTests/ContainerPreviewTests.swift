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

    private func container(_ entries: [(String, Data)]) throws -> Data {
        try ASiCEPackager().package(files:
            [ASiCEPackager.Entry(path: "mimetype", data: Data(ASiCEPackager.asicMimeType.utf8), storeUncompressed: true)]
            + entries.map { ASiCEPackager.Entry(path: $0.0, data: $0.1) })
    }

    private func pdf(pages: Int) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 60, height: 80)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    func testALongDocumentShowsAtMostThirtyPagesAndSaysSo() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try container([("sken.pdf", try pdf(pages: 40))])))
        let rendered = try XCTUnwrap(PDFDocument(data: preview.renderedPDF(containerName: "sken.asice")))
        XCTAssertEqual(rendered.pageCount, 1 + ContainerPreview.maximumPreviewPages)
        XCTAssertTrue(rendered.page(at: 0)?.string?.contains("Náhľad ukazuje prvých 30 strán z 40.") == true)

        let short = try XCTUnwrap(ContainerPreview(container: try container([("a.pdf", try pdf(pages: 2))])))
        XCTAssertFalse(short.summaryLines(containerName: "a.asice", pages: (2, 2)).contains { $0.hasPrefix("Náhľad ukazuje") })
    }

    func testATimestampedSignatureWithADiacriticNameIsReadAsClaimed() throws {
        let xml = """
            <asic:XAdESSignatures xmlns:asic="http://uri.etsi.org/02918/v1.2.1#" xmlns:ds="http://www.w3.org/2000/09/xmldsig#" xmlns:xades="http://uri.etsi.org/01903/v1.3.2#">
            <ds:Signature><ds:SignedInfo><ds:Reference URI="zmluva%20%C4%8D.%201.pdf"/><ds:Reference URI="#xades-props"/></ds:SignedInfo>
            <ds:Object><xades:QualifyingProperties><xades:SignedProperties><xades:SignedSignatureProperties>
            <xades:SigningTime>2026-12-01T08:30:00Z</xades:SigningTime></xades:SignedSignatureProperties></xades:SignedProperties>
            <xades:UnsignedProperties><xades:UnsignedSignatureProperties><xades:SignatureTimeStamp/></xades:UnsignedSignatureProperties></xades:UnsignedProperties>
            </xades:QualifyingProperties></ds:Object></ds:Signature></asic:XAdESSignatures>
            """
        let preview = try XCTUnwrap(ContainerPreview(container: try container([
            ("zmluva č. 1.pdf", try pdf(pages: 1)),
            ("META-INF/signatures001.xml", Data(xml.utf8)),
        ])))
        let signature = try XCTUnwrap(preview.signatures.first)
        XCTAssertTrue(signature.hasSignatureTimestamp)
        XCTAssertNil(signature.signer)
        XCTAssertEqual(signature.covers, ["zmluva č. 1.pdf"])
        let lines = preview.summaryLines(containerName: "zmluva.asice")
        XCTAssertTrue(lines.contains("  Podpisujúci neuvedený · 1. 12. 2026 09:30 · s časovou pečiatkou"), lines.description)
        XCTAssertTrue(lines.contains("    Pokrýva: zmluva č. 1.pdf"), lines.description)
    }

    func testACadesContainerIsNotCalledUnsigned() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try container([
            ("faktura.pdf", try pdf(pages: 1)),
            ("META-INF/ASiCManifest.xml", Data("<ASiCManifest/>".utf8)),
            ("META-INF/signature001.p7s", Data([0x30, 0x82])),
        ])))
        XCTAssertEqual(preview.cadesSignatureCount, 1)
        let lines = preview.summaryLines(containerName: "faktura.asice")
        XCTAssertFalse(lines.contains("Bez podpisu"), lines.description)
        XCTAssertTrue(lines.contains("Podpisy: 1"), lines.description)
        XCTAssertTrue(lines.contains("  CAdES: 1, podrobnosti ukáže Chevron7"), lines.description)
    }
}
