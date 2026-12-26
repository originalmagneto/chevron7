// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Chevron7TestSupport
import Foundation
import XCTest
@testable import Chevron7App

final class ZakoVerificationFilesTests: XCTestCase {
    private func container() throws -> ElectronicOriginal {
        var signature = E2EEvidenceFixtures.Signature()
        signature.format = "XAdES-BASELINE-T"
        let objects = ["Prvá/Príloha.pdf", "Druhá/Príloha.pdf"].enumerated().map { index, name in
            var object = E2EEvidenceFixtures.DataObject(name: name)
            object.coveredBy = [signature.id]
            object.pages = index + 1
            return object
        }
        let source = try ASiCEPackager().package(files: objects.map { .init(path: $0.name, data: $0.bytes) })
        var pdf = E2EEvidenceFixtures.PDF()
        pdf.asicDataObjectCount = objects.count
        let evidence = try ConversionEvidence.decode(payloadJSON: E2EEvidenceFixtures.payload(
            signatures: [signature], pdf: pdf, dataObjects: objects))
        return try ElectronicOriginal.make(sourceName: "spis.asice", sourceData: source, evidence: evidence)
    }

    func testCoverageUsesLastRevisionAndPreservesAuthorizationOrderAndMultiplicity() throws {
        var original = try container()
        var first = original.files[0]
        first.documentNames.insert("Earlier", at: 0)
        var a = original.authorizations[0]
        a.signerName = "Anna"
        a.documentNames = [first.documentNames.last!, first.documentNames.last!.decomposedStringWithCanonicalMapping]
        var b = original.authorizations[0]
        b.signerName = "Boris"
        var earlier = a
        earlier.documentNames = ["Earlier"]
        var nested = b
        nested.fileEntryName = first.entryName.decomposedStringWithCanonicalMapping
        original.authorizations = [a, nested, b, earlier, a, nested]
        let rows = ZakoVerificationPresentation.FileRows(original)
        XCTAssertEqual(rows.containerSigners(for: first), ["Anna", "Boris", "Anna"])
        XCTAssertEqual(rows.nestedSignatures(for: first), [nested, nested])
        XCTAssertEqual(rows.containerSigners(for: original.files[1]), ["Boris"])
        XCTAssertTrue(rows.nestedSignatures(for: original.files[1]).isEmpty)
        first.documentNames.removeAll()
        XCTAssertTrue(rows.containerSigners(for: first).isEmpty)
    }

    func testAdjacentAndSeparatedCoverageGroupsKeepRepeatedSignersInOrder() throws {
        var original = try container()
        var a = original.authorizations[0]
        a.signerName = "Anna"
        var b = a
        b.signerName = "Boris"
        var c = a
        c.signerName = "Cyril"
        c.documentNames = original.files[1].documentNames
        var nested = a
        nested.fileEntryName = original.files[0].entryName
        original.authorizations = [a, nested, b, c, b, b]
        let rows = ZakoVerificationPresentation.FileRows(original)
        XCTAssertEqual(rows.containerSigners(for: original.files[0]), ["Anna", "Boris", "Boris", "Boris"])
        XCTAssertEqual(rows.containerSigners(for: original.files[1]), ["Anna", "Boris", "Cyril", "Boris", "Boris"])
    }

    func testFileFactsUseLastFormatAndFirstMatchingPageCountEvenWhenNil() throws {
        var original = try container()
        var file = original.files[0]
        var latest = original.documents[0]
        latest.formatOther = "PDF/A-3"
        original.documents.append(latest)
        let first = try XCTUnwrap(original.evidence.pdf?.dataObjects.first)
        original.evidence.pdf?.dataObjects.append(first)
        let rows = ZakoVerificationPresentation.FileRows(original)
        XCTAssertEqual(rows.facts(for: file), "PDF/A-3 · 1 strana")
        original.evidence.pdf?.dataObjects[0].pages = nil
        let refreshed = ZakoVerificationPresentation.FileRows(original)
        XCTAssertEqual(refreshed.facts(for: file), "PDF/A-3")
        file.kind = .jpeg
        XCTAssertEqual(refreshed.facts(for: file), "PDF/A-3 · Obrázok")
        file.kind = .png
        XCTAssertEqual(refreshed.facts(for: file), "PDF/A-3 · Obrázok")
        file.kind = .pdf
        file.entryName = "absent.pdf"
        XCTAssertEqual(refreshed.facts(for: file), "PDF")
    }

    func testReorderingAndReverificationUseTheCurrentSnapshot() throws {
        var original = try container()
        let previous = ZakoVerificationPresentation.FileRows(original)
        original.files.reverse()
        original.authorizations[0].signerName = "Nový podpis"
        original.authorizations[0].documentNames = original.files[0].documentNames
        let current = ZakoVerificationPresentation.FileRows(original)
        XCTAssertEqual(current.containerSigners(for: original.files[0]), ["Nový podpis"])
        XCTAssertTrue(current.containerSigners(for: original.files[1]).isEmpty)
        XCTAssertFalse(previous.containerSigners(for: original.files[1]).isEmpty)
        XCTAssertTrue(current.facts(for: original.files[0]).hasSuffix(" · 2 strany"))
        XCTAssertTrue(current.facts(for: original.files[1]).hasSuffix(" · 1 strana"))
    }
}
