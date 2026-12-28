// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import PDFKit
import SwiftUI
import XCTest
@testable import Chevron7Kit

/// Quick Look's view of a signed file: structure only, and it says it is not a validation.
final class ContainerPreviewTests: XCTestCase {
    private static var engineResources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("engine/src/test/resources/digital/slovensko/autogram")
    }

    /// Files DSS signed for the engine's own tests.
    private func engineFixture(_ name: String) throws -> Data {
        try Data(contentsOf: Self.engineResources.appendingPathComponent(name))
    }

    // MARK: - Containers

    func testASignedContainerShowsItsFilesSignatureAndPages() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try engineFixture("sample_pdf_xades.asice")))

        let inner = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(preview.pdfs.first).data))
        XCTAssertEqual(preview.kind, .container)
        XCTAssertEqual(preview.files, [ContainerPreview.File(name: "sample.pdf", size: 11577, pageCount: inner.pageCount)])
        XCTAssertEqual(preview.signatures.count, 1)
        let signature = try XCTUnwrap(preview.signatures.first)
        XCTAssertFalse(signature.signer?.isEmpty ?? true)
        XCTAssertEqual(signature.claimedSigningTime, ISO8601DateFormatter().date(from: "2023-10-27T15:50:56Z"))
        XCTAssertFalse(signature.hasSignatureTimestamp)
        XCTAssertEqual(signature.format, .xades)
        XCTAssertEqual(signature.level, "B")
        XCTAssertEqual(signature.covers, ["sample.pdf"])

        let lines = preview.summaryLines(containerName: "zmluva.asice")
        XCTAssertEqual(lines.first, "ASiC-E · XAdES · Neoverené")
        XCTAssertEqual(lines[1], "zmluva.asice")
        XCTAssertEqual(lines[2], "Podpísaný kontajner · 1 súbor · 1 podpis")
        XCTAssertTrue(lines.contains("Neoverené"), lines.description)
        XCTAssertTrue(lines.contains("XAdES BASELINE B"), lines.description)
        XCTAssertTrue(lines.contains("Čas podpisu: 27. 10. 2023 17:50, údaj z podpisu"), lines.description)
        XCTAssertTrue(lines.contains("Časová pečiatka: bez časovej pečiatky"), lines.description)
        XCTAssertTrue(lines.contains("Pokrýva: sample.pdf"), lines.description)

        let rendered = try XCTUnwrap(PDFDocument(data: preview.renderedPDF(containerName: "zmluva.asice")))
        XCTAssertEqual(rendered.pageCount, 1 + inner.pageCount)
        let page = try XCTUnwrap(rendered.page(at: 0)?.string)
        XCTAssertTrue(page.contains("Neoverené"), page)
        XCTAssertTrue(page.contains("Čas podpisu"), page)
    }

    /// The column beside a selected file in Finder: everything fits its width, in both
    /// appearances, and grows downwards. CHEVRON7_PANE_SNAPSHOTS names a folder for the images.
    @MainActor
    func testTheRundownFitsFindersNarrowColumn() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try engineFixture("sample_pdf_xades.asice")))
        let summary = preview.summary(name: "Zmluva o poskytovaní právnych služieb s veľmi dlhým názvom.asice")
        for scheme in [ColorScheme.light, .dark] {
            for width in [220.0, 300.0] {
                let renderer = ImageRenderer(content: ContainerRundownView(summary: summary)
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(scheme == .light ? Color.white : Color(white: 0.13))
                    .environment(\.colorScheme, scheme))
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.nsImage)
                XCTAssertEqual(image.size.width, width, accuracy: 1)
                XCTAssertGreaterThan(image.size.height, 300)
                XCTAssertLessThan(image.size.height, 1200)
                if let folder = ProcessInfo.processInfo.environment["CHEVRON7_PANE_SNAPSHOTS"],
                   let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: folder)
                        .appendingPathComponent("pane-\(scheme)-\(Int(width)).png"))
                }
            }
        }
    }

    /// Finder's column gets the rundown, the Quick Look window the pages, also after resizing.
    @MainActor
    func testThePreviewFollowsItsWidth() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try engineFixture("sample_pdf_xades.asice")))
        let view = ContainerPreviewView(preview: preview, name: "zmluva.asice",
                                        frame: NSRect(x: 0, y: 0, width: 280, height: 700))
        XCTAssertEqual(view.rundown?.isHidden, false)
        XCTAssertNil(view.pages, "The pages are not rendered for a column that cannot show them.")
        try snapshot(view, "preview-column")

        view.setFrameSize(NSSize(width: 720, height: 700))
        XCTAssertEqual(view.rundown?.isHidden, true)
        XCTAssertEqual(view.pages?.isHidden, false)
        XCTAssertEqual(view.pages?.document?.pageCount, 1 + (preview.files.first?.pageCount ?? 0))
        try snapshot(view, "preview-window")

        view.setFrameSize(NSSize(width: 300, height: 700))
        XCTAssertEqual(view.rundown?.isHidden, false)
        XCTAssertEqual(view.pages?.isHidden, true)
    }

    @MainActor
    private func snapshot(_ view: NSView, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["CHEVRON7_PANE_SNAPSHOTS"] else { return }
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }

    func testAnUnsignedContainerSaysSoAndAPDFIsNoContainer() throws {
        let container = try ASiCEPackager().package(files: [
            ASiCEPackager.Entry(path: "mimetype", data: Data(ASiCEPackager.asicMimeType.utf8), storeUncompressed: true),
            ASiCEPackager.Entry(path: "príloha.xml", data: Data("<a/>".utf8)),
        ])
        let preview = try XCTUnwrap(ContainerPreview(container: container))
        XCTAssertTrue(preview.signatures.isEmpty)
        XCTAssertTrue(preview.pdfs.isEmpty)
        let lines = preview.summaryLines(containerName: "x.asice")
        XCTAssertTrue(lines.contains("Bez podpisu"), lines.description)
        XCTAssertFalse(lines.contains("Neoverené"), lines.description)
        XCTAssertTrue(lines.contains("Obsah súborov ukáže Chevron7."), lines.description)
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

    func testATimestampedMandateSignatureIsReadAsClaimed() throws {
        let certificate = QuickLookFixtures.signerCertificate.base64EncodedString()
        let token = QuickLookFixtures.timestampToken.base64EncodedString()
        let xml = """
            <asic:XAdESSignatures xmlns:asic="http://uri.etsi.org/02918/v1.2.1#" xmlns:ds="http://www.w3.org/2000/09/xmldsig#" xmlns:xades="http://uri.etsi.org/01903/v1.3.2#">
            <ds:Signature><ds:SignedInfo><ds:Reference URI="zmluva%20%C4%8D.%201.pdf"/><ds:Reference URI="#xades-props"/></ds:SignedInfo>
            <ds:KeyInfo><ds:X509Data><ds:X509Certificate>\(certificate)</ds:X509Certificate></ds:X509Data></ds:KeyInfo>
            <ds:Object><xades:QualifyingProperties><xades:SignedProperties><xades:SignedSignatureProperties>
            <xades:SigningTime>2026-12-01T08:30:00Z</xades:SigningTime></xades:SignedSignatureProperties></xades:SignedProperties>
            <xades:UnsignedProperties><xades:UnsignedSignatureProperties><xades:SignatureTimeStamp>
            <xades:EncapsulatedTimeStamp>\(token)</xades:EncapsulatedTimeStamp></xades:SignatureTimeStamp>
            </xades:UnsignedSignatureProperties></xades:UnsignedProperties>
            </xades:QualifyingProperties></ds:Object></ds:Signature></asic:XAdESSignatures>
            """
        let preview = try XCTUnwrap(ContainerPreview(container: try container([
            ("zmluva č. 1.pdf", try pdf(pages: 1)),
            ("META-INF/signatures001.xml", Data(xml.utf8)),
        ])))
        let signature = try XCTUnwrap(preview.signatures.first)
        XCTAssertEqual(signature.signer, "MANDATÁR JUDr. Jana Vzorová OPRÁVNENIE 9999")
        XCTAssertEqual(signature.organization, "Advokátska kancelária Vzor")
        XCTAssertEqual(signature.issuer, "Testovacia CA Chevron7, Chevron7 Test")
        XCTAssertTrue(signature.isMandate)
        XCTAssertEqual(signature.level, "T")
        XCTAssertEqual(signature.timestamp?.authority, "Testovacia TSA Chevron7")
        XCTAssertEqual(signature.timestamp?.time, ISO8601DateFormatter().date(from: "2026-12-17T18:21:19Z"))
        XCTAssertEqual(signature.covers, ["zmluva č. 1.pdf"])

        let lines = preview.summaryLines(containerName: "zmluva.asice")
        XCTAssertTrue(lines.contains("MANDATÁR JUDr. Jana Vzorová OPRÁVNENIE 9999"), lines.description)
        XCTAssertTrue(lines.contains("XAdES BASELINE T · Mandátny certifikát · Časová pečiatka"), lines.description)
        XCTAssertTrue(lines.contains("Čas podpisu: 1. 12. 2026 09:30, údaj z podpisu"), lines.description)
        XCTAssertTrue(lines.contains("Časová pečiatka: 17. 12. 2026 19:21 · Testovacia TSA Chevron7"), lines.description)
        XCTAssertTrue(lines.contains("Vydavateľ: Testovacia CA Chevron7, Chevron7 Test"), lines.description)
        XCTAssertTrue(lines.contains("Pokrýva: zmluva č. 1.pdf"), lines.description)

        // Two signatures in one file are two cards, each with its own data.
        let second = xml.components(separatedBy: "<ds:Signature>")[1].components(separatedBy: "</ds:Signature>")[0]
            .replacingOccurrences(of: certificate, with: "")
            .replacingOccurrences(of: "<xades:SignatureTimeStamp>", with: "<xades:Other>")
            .replacingOccurrences(of: "</xades:SignatureTimeStamp>", with: "</xades:Other>")
            .replacingOccurrences(of: "2026-12-01T08:30:00Z", with: "2026-12-02T10:00:00Z")
            .replacingOccurrences(of: "zmluva%20%C4%8D.%201.pdf", with: "dodatok.pdf")
        let twoSignatures = xml.replacingOccurrences(of: "</asic:XAdESSignatures>",
                                                     with: "<ds:Signature>\(second)</ds:Signature></asic:XAdESSignatures>")
        let both = try XCTUnwrap(ContainerPreview(container: try container([
            ("zmluva č. 1.pdf", try pdf(pages: 1)),
            ("dodatok.pdf", try pdf(pages: 1)),
            ("META-INF/signatures001.xml", Data(twoSignatures.utf8)),
        ])))
        XCTAssertEqual(both.signatures.count, 2)
        XCTAssertEqual(both.signatures[0].signer, "MANDATÁR JUDr. Jana Vzorová OPRÁVNENIE 9999")
        XCTAssertEqual(both.signatures[0].level, "T")
        XCTAssertEqual(both.signatures[0].covers, ["zmluva č. 1.pdf"])
        XCTAssertNil(both.signatures[1].signer)
        XCTAssertEqual(both.signatures[1].level, "B")
        XCTAssertNil(both.signatures[1].timestamp)
        XCTAssertEqual(both.signatures[1].claimedSigningTime, ISO8601DateFormatter().date(from: "2026-12-02T10:00:00Z"))
        XCTAssertEqual(both.signatures[1].covers, ["dodatok.pdf"])
        XCTAssertEqual(both.summaryLines(containerName: "a.asice")[2], "Podpísaný kontajner · 2 súbory · 2 podpisy")

        // A signature without a certificate or a readable token still says what it has.
        let bare = try XCTUnwrap(ContainerPreview(container: try container([
            ("a.pdf", try pdf(pages: 1)),
            ("META-INF/signatures001.xml", Data(xml
                .replacingOccurrences(of: certificate, with: "")
                .replacingOccurrences(of: token, with: "AAAA").utf8)),
        ])))
        XCTAssertNil(bare.signatures.first?.signer)
        XCTAssertTrue(bare.summaryLines(containerName: "a.asice").contains("Podpisujúci neuvedený"))
        XCTAssertTrue(bare.summaryLines(containerName: "a.asice").contains("Časová pečiatka: áno, údaje neprečítané"))
    }

    func testTheEnginesTimestampedXAdESIsReadWithItsToken() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try engineFixture("fs_forms/signed_indented_ts.asice")))
        let signature = try XCTUnwrap(preview.signatures.first)
        XCTAssertEqual(preview.signatures.count, 1)
        XCTAssertEqual(signature.level, "T")
        XCTAssertNotNil(signature.timestamp?.time)
        XCTAssertNotNil(signature.timestamp?.authority)
        XCTAssertTrue(preview.summaryLines(containerName: "x.asice").contains("XAdES BASELINE T · Časová pečiatka"))
    }

    func testACadesContainerIsReadFromItsSignatureAndManifest() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try engineFixture("sample_pdf_cades.asice")))
        XCTAssertEqual(preview.unreadableSignatureCount, 0)
        let signature = try XCTUnwrap(preview.signatures.first)
        XCTAssertEqual(signature.format, .cades)
        XCTAssertEqual(signature.level, "B")
        XCTAssertEqual(signature.signer, "Jano Suchal")
        XCTAssertEqual(signature.claimedSigningTime, ISO8601DateFormatter().date(from: "2023-10-27T15:45:52Z"))
        XCTAssertEqual(signature.covers, ["sample.pdf"])
        XCTAssertEqual(preview.summaryLines(containerName: "faktura.asice").first, "ASiC-E · CAdES · Neoverené")
    }

    func testCadesCoverageKeepsManifestOrderAndMatchesEachSignatureOnlyOncePerManifest() throws {
        let shared = """
        <ASiCManifest xmlns="urn:example">
          <SigReference URI="META-INF/b.p7s"/><SigReference URI="META-INF/a.p7s"/>
          <SigReference URI="META-INF/b.p7s"/>
          <DataObjectReference URI="first%20file.pdf"/><DataObjectReference/>
          <DataObjectReference URI="other.txt"/><DataObjectReference URI="other.txt"/>
        </ASiCManifest>
        """
        let second = """
        <ASiCManifest><SigReference URI="META-INF/b.p7s"/><DataObjectReference URI="bad%XX"/></ASiCManifest>
        """
        let preview = try XCTUnwrap(ContainerPreview(container: try container([
            ("META-INF/ASiCManifest01.xml", Data(shared.utf8)),
            ("META-INF/ASiCManifest02.xml", Data(second.utf8)),
            ("META-INF/b.p7s", QuickLookFixtures.timestampedCMS),
            ("META-INF/a.p7s", QuickLookFixtures.timestampedCMS),
            ("META-INF/broken.p7s", Data([0x30, 0x82])),
        ])))
        let files = ["first file.pdf", "other.txt", "other.txt"]
        XCTAssertEqual(preview.signatures.map(\.covers), [files, files + ["bad%XX"]])
        XCTAssertEqual(preview.unreadableSignatureCount, 1)
    }

    func testCadesIgnoresMissingNestedOrInexactSignatureReferences() throws {
        let unmatched = """
        <ASiCManifest>
          <SigReference/><SigReference URI="META-INF/A.p7s"/><SigReference URI="META-INF/%61.p7s"/>
          <Nested><SigReference URI="META-INF/a.p7s"/></Nested>
          <DataObjectReference URI="unrelated.pdf"/>
        </ASiCManifest>
        """
        let preview = try XCTUnwrap(ContainerPreview(container: try container([
            ("META-INF/ASiCManifest.xml", Data(unmatched.utf8)),
            ("META-INF/ASiCManifest-broken.xml", Data([0x00, 0xff])),
            ("META-INF/a.p7s", QuickLookFixtures.timestampedCMS),
        ])))
        XCTAssertEqual(preview.signatures.map(\.covers), [[]])
    }

    func testAnUnreadableCadesSignatureIsStillCounted() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try container([
            ("faktura.pdf", try pdf(pages: 1)),
            ("META-INF/ASiCManifest.xml", Data("<ASiCManifest/>".utf8)),
            ("META-INF/signature001.p7s", Data([0x30, 0x82])),
        ])))
        XCTAssertEqual(preview.unreadableSignatureCount, 1)
        XCTAssertEqual(preview.signatureCount, 1)
        let lines = preview.summaryLines(containerName: "faktura.asice")
        XCTAssertFalse(lines.contains("Bez podpisu"), lines.description)
        XCTAssertTrue(lines.contains("Podpisy (1)"), lines.description)
        XCTAssertTrue(lines.contains("1 ďalší podpis CAdES, podrobnosti ukáže Chevron7."), lines.description)
    }

    // MARK: - PDFs

    /// A PDF with a synthetic signature dictionary appended after its end: enough for the
    /// scan, which reads structure and verifies nothing.
    private func signedPDF(cms: Data, documentTimestamp: Data? = nil, dss: Bool = false) throws -> Data {
        var data = try pdf(pages: 2)
        func hex(_ bytes: Data) -> String { bytes.map { String(format: "%02X", $0) }.joined() + String(repeating: "0", count: 64) }
        func append(_ text: String) { data.append(Data(text.utf8)) }
        let first = data.count + 400
        append("\n90 0 obj\n<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /ETSI.CAdES.detached ")
        append("/M (D:20261217192119+01'00') /ByteRange [0 100 200 \(first - 200)] /Contents <\(hex(cms))> >>\nendobj\n")
        if dss { append("91 0 obj\n<< /Type /DSS /Certs [] >>\nendobj\n") }
        if let documentTimestamp {
            append("92 0 obj\n<< /Type /DocTimeStamp /Filter /Adobe.PPKLite /SubFilter /ETSI.RFC3161 ")
            append("/ByteRange [0 300 400 \(data.count + 600)] /Contents <\(hex(documentTimestamp))> >>\nendobj\n")
        }
        return data
    }

    func testASignedPDFShowsItsPAdESSignatureAndDocumentTimestamp() throws {
        let data = try signedPDF(cms: QuickLookFixtures.timestampedCMS, documentTimestamp: QuickLookFixtures.timestampToken, dss: true)
        let preview = try XCTUnwrap(ContainerPreview(pdf: data, name: "rozsudok.pdf"))
        XCTAssertEqual(preview.kind, .pdf)
        XCTAssertEqual(preview.files.first?.pageCount, 2)
        let signature = try XCTUnwrap(preview.signatures.first)
        XCTAssertEqual(signature.format, .pades)
        XCTAssertEqual(signature.level, "LTA")
        XCTAssertEqual(signature.signer, "MANDATÁR JUDr. Jana Vzorová OPRÁVNENIE 9999")
        XCTAssertEqual(signature.claimedSigningTime, ISO8601DateFormatter().date(from: "2026-12-17T18:21:19Z"))
        XCTAssertEqual(signature.timestamp?.authority, "Testovacia TSA Chevron7")
        XCTAssertNil(signature.embeddedIn)
        XCTAssertEqual(preview.documentTimestamps.count, 1)
        XCTAssertEqual(preview.documentTimestamps.first?.timestamp.authority, "Testovacia TSA Chevron7")

        let lines = preview.summaryLines(containerName: "rozsudok.pdf")
        XCTAssertEqual(lines.first, "PDF · PAdES · Neoverené")
        XCTAssertEqual(lines[2], "Podpísané PDF · 2 strany · 1 podpis · 1 časová pečiatka")
        XCTAssertTrue(lines.contains("PAdES BASELINE LTA · Mandátny certifikát · Časová pečiatka"), lines.description)
        XCTAssertTrue(lines.contains("Časové pečiatky dokumentu (1)"), lines.description)
        XCTAssertTrue(lines.contains("Čas: 17. 12. 2026 19:21"), lines.description)
        XCTAssertEqual(PDFDocument(data: preview.renderedPDF(containerName: "rozsudok.pdf"))?.pageCount, 3)

        // Without later validation data the same signature reads as T.
        let plain = try XCTUnwrap(ContainerPreview(pdf: try signedPDF(cms: QuickLookFixtures.timestampedCMS), name: "a.pdf"))
        XCTAssertEqual(plain.signatures.first?.level, "T")
    }

    func testTheEnginesSignedPDFIsRead() throws {
        let preview = try XCTUnwrap(ContainerPreview(pdf: try engineFixture("sample_signed.pdf"), name: "sample_signed.pdf"))
        let signature = try XCTUnwrap(preview.signatures.first)
        XCTAssertEqual(signature.format, .pades)
        XCTAssertNotNil(signature.signer)
        XCTAssertNotNil(signature.claimedSigningTime)
        XCTAssertEqual(signature.covers, ["sample_signed.pdf"])
    }

    func testAnUnsignedPDFSaysItHasNoSignature() throws {
        let preview = try XCTUnwrap(ContainerPreview(pdf: try pdf(pages: 3), name: "návrh.pdf"))
        XCTAssertTrue(preview.signatures.isEmpty)
        let lines = preview.summaryLines(containerName: "návrh.pdf")
        XCTAssertEqual(lines.first, "PDF")
        XCTAssertEqual(lines[2], "PDF bez podpisu · 3 strany")
        XCTAssertTrue(lines.contains("Bez podpisu"), lines.description)
        XCTAssertEqual(PDFDocument(data: preview.renderedPDF(containerName: "návrh.pdf"))?.pageCount, 4)
        XCTAssertNil(ContainerPreview(pdf: Data("PK\u{3}\u{4}".utf8), name: "x.pdf"))
    }

    func testAPDFSignatureInsideAContainerIsShownWithItsFile() throws {
        let preview = try XCTUnwrap(ContainerPreview(container: try container([
            ("rozsudok.pdf", try signedPDF(cms: QuickLookFixtures.timestampedCMS)),
        ])))
        XCTAssertEqual(preview.files.first?.embeddedSignatureCount, 1)
        XCTAssertEqual(preview.signatures.first?.embeddedIn, "rozsudok.pdf")
        let lines = preview.summaryLines(containerName: "spis.asice")
        XCTAssertEqual(lines[2], "Kontajner bez vlastného podpisu · 1 súbor · 1 podpis")
        XCTAssertTrue(lines.contains("Umiestnenie: podpis vnútri súboru rozsudok.pdf"), lines.description)
        XCTAssertTrue(lines.contains { $0.hasPrefix("rozsudok.pdf · PDF · ") && $0.hasSuffix("2 strany · 1 podpis v PDF") }, lines.description)
    }

    // MARK: - Honesty and robustness

    func testThePreviewNeverClaimsValidity() throws {
        let previews = [
            ContainerPreview(container: try engineFixture("sample_pdf_xades.asice")),
            ContainerPreview(container: try engineFixture("sample_pdf_cades.asice")),
            ContainerPreview(container: try engineFixture("fs_forms/signed_indented_ts.asice")),
            ContainerPreview(pdf: try engineFixture("sample_signed.pdf"), name: "a.pdf"),
            ContainerPreview(pdf: try signedPDF(cms: QuickLookFixtures.timestampedCMS,
                                                documentTimestamp: QuickLookFixtures.timestampToken, dss: true), name: "b.pdf"),
            ContainerPreview(pdf: try pdf(pages: 1), name: "c.pdf"),
        ]
        for preview in previews {
            let text = try XCTUnwrap(preview).summaryLines(containerName: "x").joined(separator: "\n").lowercased()
            for word in ["platn", "overený", "overená", "overené podp", "dôveryhodn", "kvalifikovan"] {
                XCTAssertFalse(text.contains(word), "\(word) in \(text)")
            }
        }
    }

    func testHostileBytesNeverTrap() throws {
        // A length of eight bytes, and one past the end.
        XCTAssertNil(DERNode.firstTLV(bytes: [0x30, 0x88, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], at: 0))
        XCTAssertNil(DERNode.firstTLV(bytes: [0x30, 0x84, 0x7F, 0xFF, 0xFF, 0xFF, 0x00], at: 0))
        XCTAssertNil(DERNode.firstTLV(bytes: [0x30, 0x80], at: 0))
        XCTAssertNil(CMSSignatureSummary(der: Data([0x30, 0x03, 0x06, 0x01])))
        XCTAssertNil(CMSSignatureSummary.timestampToken(Data(repeating: 0xA0, count: 64)))

        var generator = SeededGenerator(seed: 0xC7_0E1)
        for _ in 0..<200 {
            let noise = Data((0..<Int.random(in: 1...300, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
            _ = CMSSignatureSummary(der: Data([0x30, 0x82, 0x01, 0x00]) + noise)
            _ = CMSSignatureSummary.timestampToken(noise)
            let hex = noise.map { String(format: "%02x", $0) }.joined()
            let pdf = Data("%PDF-1.7\n1 0 obj << /ByteRange [0 99999999999999999999 1 2] /Contents <\(hex)> /M (D:9) >> endobj".utf8)
            _ = ContainerPreview(pdf: pdf, name: "x.pdf")?.summaryLines(containerName: "x.pdf")
            _ = ContainerPreview(container: try container([("META-INF/signature001.p7s", noise)]))?.summaryLines(containerName: "x")
        }
    }

    func testManySignaturesContinueOnAnotherSummaryPage() throws {
        let card = PreviewSummary.Card(symbol: nil, initials: "JV", title: "MANDATÁR JUDr. Jana Vzorová OPRÁVNENIE 9999",
                                       subtitle: "Advokátska kancelária Vzor", chips: ["XAdES BASELINE T", "Časová pečiatka"],
                                       rows: [.init(label: "Čas podpisu", value: "1. 12. 2026 09:30, údaj z podpisu"),
                                              .init(label: "Pokrýva", value: "zmluva.pdf")])
        let summary = PreviewSummary(blocks: [
            .header(.init(badges: ["ASiC-E"], title: "spis.asice", subtitle: "Podpísaný kontajner", symbol: "signature",
                          showsUnverified: true)),
            .section(title: "Podpisy", count: 12),
        ] + Array(repeating: .card(card), count: 12) + [.footer("Ďalej nasledujú strany dokumentu.")])
        let pages = PreviewSummaryRenderer.paginate(summary.blocks)
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertEqual(pages.flatMap { $0 }.count, summary.blocks.count)
        let limit = PreviewSummaryRenderer.pageSize.height - PreviewSummaryRenderer.bottom
        XCTAssertTrue(pages.flatMap { $0 }.allSatisfy { $0.y + $0.height <= limit })
        let rendered = try XCTUnwrap(PDFDocument(data: PreviewSummaryRenderer.render(summary)))
        XCTAssertEqual(rendered.pageCount, pages.count)
        XCTAssertTrue(rendered.page(at: 1)?.string?.contains("Prehľad Chevron7 · 2/\(pages.count)") == true)
    }

    func testInitialsSkipRolesTitlesAndNumbers() {
        XCTAssertEqual(ContainerPreview.initials("MANDATÁR JUDr. Jana Vzorová OPRÁVNENIE 9999"), "JV")
        XCTAssertEqual(ContainerPreview.initials("Jano Suchal"), "JS")
        XCTAssertEqual(ContainerPreview.initials("Mgr. Ján"), "J")
        XCTAssertNil(ContainerPreview.initials("OPRÁVNENIE 1046"))
        XCTAssertNil(ContainerPreview.initials(nil))
    }

    func testPDFDatesKeepTheirOffset() {
        XCTAssertEqual(PDFSignatureScan.pdfDate("D:20261217192119+01'00'"), ISO8601DateFormatter().date(from: "2026-12-17T18:21:19Z"))
        XCTAssertEqual(PDFSignatureScan.pdfDate("D:20261217182119Z"), ISO8601DateFormatter().date(from: "2026-12-17T18:21:19Z"))
        XCTAssertNil(PDFSignatureScan.pdfDate("D:x"))
    }
}

/// SplitMix64, so a failure in the noise test can be replayed.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
