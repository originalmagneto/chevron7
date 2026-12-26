// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CryptoKit
import XCTest
@testable import Chevron7Kit

/// The SAK clause joins the client's container without touching what the client signed, and a
/// signed result is saved only when the advocate's new signature covers every document.
final class AuthorizationContainerTests: XCTestCase {
    private let document = Data("%PDF-1.4 zmluva podpísaná klientom".utf8)
    private let clauseBytes = Data("%PDF-1.7 doložka z registra".utf8)
    private let documentName = "Zmluva o prevode.pdf"

    func testTheClauseJoinsTheContainerAndEveryClientEntryKeepsItsBytes() throws {
        let client = try clientContainer()
        let clause = try AuthorizationContainer.Clause(fileName: "Doložka autorizácie.pdf", data: clauseBytes)

        let repacked = try AuthorizationContainer.adding(clause, to: client)

        let before = try XCTUnwrap(ASiCEContainerVerifier.readEntries(client))
        let after = Dictionary(try XCTUnwrap(ASiCEContainerVerifier.readEntries(repacked)).map { ($0.name, $0.data) },
                               uniquingKeysWith: { first, _ in first })
        for entry in before where entry.name != "META-INF/manifest.xml" {
            XCTAssertEqual(after[entry.name], entry.data, entry.name)
        }
        XCTAssertEqual(after["Doložka autorizácie.pdf"], clauseBytes)
        let manifest = String(decoding: try XCTUnwrap(after["META-INF/manifest.xml"]), as: UTF8.self)
        XCTAssertTrue(manifest.contains(#"<manifest:file-entry manifest:full-path="Doložka autorizácie.pdf" manifest:media-type="application/pdf"/></manifest:manifest>"#), manifest)
        XCTAssertTrue(manifest.contains(#"full-path="Zmluva o prevode.pdf""#), manifest)
        XCTAssertEqual(try AuthorizationContainer.documents(in: repacked).map(\.name).sorted(),
                       ["Doložka autorizácie.pdf", documentName])
        // The first entry is `mimetype`, stored, as ASiC requires.
        XCTAssertEqual(repacked.prefix(4), Data([0x50, 0x4B, 0x03, 0x04]))
        XCTAssertEqual(String(decoding: repacked[30..<38], as: UTF8.self), "mimetype")
        XCTAssertEqual(repacked[8], 0)
    }

    func testANonASCIIEntryNameIsMarkedAsUTF8() throws {
        let repacked = try AuthorizationContainer.adding(
            try AuthorizationContainer.Clause(fileName: "Doložka.pdf", data: clauseBytes), to: try clientContainer())
        let name = Data("Doložka.pdf".utf8)
        let header = try XCTUnwrap(repacked.range(of: name)).lowerBound - 30
        XCTAssertEqual(UInt16(repacked[header + 6]) | UInt16(repacked[header + 7]) << 8, 0x0800)
    }

    func testTheSignedPDFIsTheExactBytesInTheContainer() throws {
        let pdfs = try AuthorizationContainer.signedPDFs(in: try clientContainer())
        XCTAssertEqual(pdfs.map(\.name), [documentName])
        XCTAssertEqual(pdfs.first?.data, document)
    }

    /// Finder can hand out a decomposed name; the ZIP name and the reference use NFC bytes.
    func testAClauseNameIsPrecomposed() throws {
        let decomposed = "Doloz\u{030C}ka autoriza\u{0301}cie.pdf"
        let clause = try AuthorizationContainer.Clause(fileName: decomposed, data: clauseBytes)
        XCTAssertEqual(Array(clause.fileName.utf8), Array("Dolo\u{017E}ka autoriz\u{00E1}cie.pdf".utf8))
    }

    func testAContainerItCannotExtendSafelyIsRefused() throws {
        let clause = try AuthorizationContainer.Clause(fileName: "Doložka.pdf", data: clauseBytes)
        XCTAssertThrowsError(try AuthorizationContainer.adding(clause, to: Data("%PDF-1.4".utf8))) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .notAContainer)
        }
        XCTAssertThrowsError(try AuthorizationContainer.adding(clause, to: try clientContainer(signed: false))) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .unsigned)
        }
        XCTAssertThrowsError(try AuthorizationContainer.adding(clause, to: try clientContainer(mimetype: "application/vnd.etsi.asic-s+zip"))) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .notASiCE)
        }
        XCTAssertThrowsError(try AuthorizationContainer.adding(clause, to: try clientContainer(extra: ["META-INF/ASiCManifest001.xml": Data("<x/>".utf8)]))) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .cadesContainer)
        }
        XCTAssertThrowsError(try AuthorizationContainer.adding(clause, to: try clientContainer(signsManifest: true))) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .manifestSigned)
        }
        let sameName = try AuthorizationContainer.Clause(fileName: "zmluva O PREVODE.pdf", data: clauseBytes)
        XCTAssertThrowsError(try AuthorizationContainer.adding(sameName, to: try clientContainer())) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .nameTaken("zmluva O PREVODE.pdf"))
        }
        XCTAssertThrowsError(try AuthorizationContainer.Clause(fileName: "doložka.docx", data: Data("PK".utf8))) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .clauseNotPDF)
        }
    }

    func testAContainerWithoutAManifestGetsOneListingEveryDocument() throws {
        let repacked = try AuthorizationContainer.adding(
            try AuthorizationContainer.Clause(fileName: "Doložka.pdf", data: clauseBytes),
            to: try clientContainer(manifest: false))
        let manifest = try XCTUnwrap(ASiCEContainerVerifier.readEntries(repacked)?.first { $0.name == "META-INF/manifest.xml" })
        let xml = String(decoding: manifest.data, as: UTF8.self)
        XCTAssertTrue(xml.contains(#"full-path="Doložka.pdf""#), xml)
        XCTAssertTrue(xml.contains(#"full-path="Zmluva o prevode.pdf""#), xml)
    }

    func testTheSignedResultIsAcceptedOnlyWhenTheNewSignatureCoversEverything() throws {
        let clause = try AuthorizationContainer.Clause(fileName: "Doložka autorizácie.pdf", data: clauseBytes)
        let repacked = try AuthorizationContainer.adding(clause, to: try clientContainer())
        let entries = try XCTUnwrap(ASiCEContainerVerifier.readEntries(repacked))

        func signed(_ covered: [(String, Data)], changing: String? = nil, timestamped: Bool = true) throws -> Data {
            var files = entries.map { ASiCEPackager.Entry(path: $0.name, data: $0.name == changing ? Data("x".utf8) : $0.data,
                                                          storeUncompressed: $0.name == "mimetype") }
            files.append(ASiCEPackager.Entry(path: "META-INF/signatures002.xml",
                                             data: signature(covering: covered, timestamped: timestamped)))
            return try ASiCEPackager().package(files: files)
        }

        let both = [(documentName, document), ("Doložka autorizácie.pdf", clauseBytes)]
        XCTAssertNoThrow(try AuthorizationContainer.verifySigned(try signed(both), from: repacked, clause: clause))
        // A URI can occur with different digests. The matching pair may be first or last.
        let wrong = (documentName, clauseBytes)
        for references in [[wrong] + both, both + [wrong]] {
            XCTAssertNoThrow(try AuthorizationContainer.verifySigned(try signed(references), from: repacked, clause: clause))
        }
        let equivalent = [(documentName, document), ("Doloz%CC%8Cka autorizácie.pdf", clauseBytes)]
        XCTAssertNoThrow(try AuthorizationContainer.verifySigned(try signed(equivalent), from: repacked, clause: clause))
        // The client's original signature and the right digest under another name cannot fill a gap.
        let mismatched = [wrong, ("other.pdf", document), both[1]]
        XCTAssertThrowsError(try AuthorizationContainer.verifySigned(try signed(mismatched), from: repacked, clause: clause)) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .notCovered(self.documentName))
        }
        // Report the first uncovered entry in archive order even when all references are missing.
        XCTAssertThrowsError(try AuthorizationContainer.verifySigned(try signed([]), from: repacked, clause: clause)) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .notCovered("Doložka autorizácie.pdf"))
        }
        XCTAssertThrowsError(try AuthorizationContainer.verifySigned(try signed([both[0]]), from: repacked, clause: clause)) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .notCovered("Doložka autorizácie.pdf"))
        }
        // A reference whose digest is not the stored bytes covers nothing.
        XCTAssertThrowsError(try AuthorizationContainer.verifySigned(
            try signed([both[0], ("Doložka autorizácie.pdf", Data("iné".utf8))]), from: repacked, clause: clause)) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .notCovered("Doložka autorizácie.pdf"))
        }
        XCTAssertThrowsError(try AuthorizationContainer.verifySigned(try signed(both, changing: "META-INF/signatures001.xml"),
                                                                     from: repacked, clause: clause)) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .existingEntryChanged("META-INF/signatures001.xml"))
        }
        XCTAssertThrowsError(try AuthorizationContainer.verifySigned(try signed(both, changing: "Doložka autorizácie.pdf"),
                                                                     from: repacked, clause: clause)) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .clauseChanged)
        }
        XCTAssertThrowsError(try AuthorizationContainer.verifySigned(try signed(both, timestamped: false),
                                                                     from: repacked, clause: clause)) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .timestampMissing)
        }
        XCTAssertThrowsError(try AuthorizationContainer.verifySigned(repacked, from: repacked, clause: clause)) {
            XCTAssertEqual($0 as? AuthorizationContainer.Failure, .signatureMissing)
        }
    }

    // MARK: - Helpers

    private func clientContainer(signed: Bool = true, mimetype: String = ASiCEPackager.asicMimeType,
                                 manifest: Bool = true, signsManifest: Bool = false,
                                 extra: [String: Data] = [:]) throws -> Data {
        var files = [
            ASiCEPackager.Entry(path: "mimetype", data: Data(mimetype.utf8), storeUncompressed: true),
            ASiCEPackager.Entry(path: documentName, data: document)
        ]
        if manifest {
            files.append(ASiCEPackager.Entry(path: "META-INF/manifest.xml", data: Data(ASiCEPackager.manifestXML(
                entries: [(path: documentName, mediaType: "application/pdf")]).utf8)))
        }
        if signed {
            var covered = [(documentName, document)]
            if signsManifest, let manifestData = files.last?.data { covered.append(("META-INF/manifest.xml", manifestData)) }
            files.append(ASiCEPackager.Entry(path: "META-INF/signatures001.xml", data: signature(covering: covered)))
        }
        for (path, data) in extra { files.append(ASiCEPackager.Entry(path: path, data: data)) }
        return try ASiCEPackager().package(files: files)
    }

    /// A XAdES signature's references as DSS writes them: a space percent-encoded, diacritics kept.
    private func signature(covering documents: [(String, Data)], timestamped: Bool = false) -> Data {
        let references = documents.map { name, data in
            let uri = name.replacingOccurrences(of: " ", with: "%20")
            let digest = Data(SHA256.hash(data: data)).base64EncodedString()
            return "<ds:Reference URI=\"\(uri)\"><ds:DigestMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#sha256\"/><ds:DigestValue>\(digest)</ds:DigestValue></ds:Reference>"
        }.joined()
        return Data("""
            <asic:XAdESSignatures xmlns:asic="http://uri.etsi.org/02918/v1.2.1#" xmlns:ds="http://www.w3.org/2000/09/xmldsig#"><ds:Signature Id="s"><ds:SignedInfo>\(references)</ds:SignedInfo>\(timestamped ? "<ds:Object><xades:QualifyingProperties xmlns:xades=\"http://uri.etsi.org/01903/v1.3.2#\"><xades:UnsignedProperties><xades:UnsignedSignatureProperties><xades:SignatureTimeStamp Id=\"t\"/></xades:UnsignedSignatureProperties></xades:UnsignedProperties></xades:QualifyingProperties></ds:Object>" : "")</ds:Signature></asic:XAdESSignatures>
            """.utf8)
    }
}
