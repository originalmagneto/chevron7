// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class KeychainPriorSignatureTests: XCTestCase {
    // Synthetic field structure only. These values do not claim cryptographic validity.
    private let value = "<< /Type /Sig /ByteRange [0 20 31 90] /Contents <01020304> >>"

    func testOnlyEmbeddedSigningRefusesPopulatedFields() {
        let pdf = form(["<< /FT /Sig /V 6 0 R >>", value])
        XCTAssertEqual(status(pdf), .populated)
        XCTAssertEqual(status(pdf, format: .attachedASIC), .clear)
    }

    func testNestedFieldsInheritTypeAndRespectOverrides() {
        let parent = "<< /FT /Sig /Kids [6 0 R 7 0 R] >>"
        let ordinary = "<< /FT /Tx /V \(value) >>"
        XCTAssertEqual(status(form([parent, ordinary, "<< /V \(value) >>"])), .populated)
        XCTAssertEqual(status(form([parent, ordinary, "<< /FT /Sig >>"])), .existingForm)
    }

    func testFilledFormGuardDoesNotTreatAnUnsignedFormAsSigned() {
        for entry in ["/FT /Tx /V (document)", "/FT /Tx /V <FEFF0041>",
                      "/FT /Ch /V (Alpha)", "/FT /Ch /V [() (Beta)]",
                      "/FT /Btn /V /Yes", "/FT /Btn /Ff 32768 /V /First"] {
            let pdf = form(["<< \(entry) >>"], content: "BT (/ByteRange [0 20 31 90]) Tj ET")
            XCTAssertEqual(status(pdf), .filledForm, entry)
            XCTAssertEqual(status(pdf, format: .attachedASIC), .clear, entry)
        }
    }

    func testInheritedFormValuesAndPriorSignatureTakePrecedence() {
        XCTAssertEqual(status(form(["<< /FT /Tx /Kids [6 0 R] >>", "<< /V (Ada) >>"])), .filledForm)
        XCTAssertEqual(status(form(["<< /V (Ada) /Kids [6 0 R] >>", "<< /FT /Tx >>"])), .filledForm)
        XCTAssertEqual(status(form(["<< /V (Ada) /Kids [6 0 R] >>", "<< /FT /Tx /V () >>"])), .existingForm)
        let fields = ["<< /Kids [6 0 R 7 0 R] >>", "<< /FT /Tx /V (Ada) >>", "<< /FT /Sig /V \(value) >>"]
        XCTAssertEqual(status(form(fields)), .populated)
    }

    func testOnlyTheActiveCatalogFormRequiresTheFullEngine() {
        let plain = form([], content: "BT (/AcroForm /Fields /ByteRange) Tj ET", formEntry: "")
        XCTAssertEqual(status(plain), .clear)
        let empty = form([], formEntry: "/AcroForm << /Fields [] >>")
        XCTAssertEqual(status(empty), .existingForm)
        XCTAssertEqual(status(empty, format: .attachedASIC), .clear)
        let indirect = form(["<< /Fields [6 0 R] >>", "<< /FT /Tx /DV (Default) >>"], formEntry: "/AcroForm 5 0 R")
        XCTAssertEqual(status(indirect), .existingForm)
        XCTAssertEqual(status(indirect, format: .attachedASIC), .clear)
    }

    func testBlankFieldsAndDefaultValuesGetTheFormWarning() {
        for field in ["<< /FT /Tx /V () >>", "<< /FT /Tx /V <FEFF> >>", "<< /FT /Tx /DV (Default) >>",
                      "<< /FT /Ch /V [] >>", "<< /FT /Ch /V [() <FEFF>] >>",
                      "<< /FT /Ch /V () >>", "<< /FT /Btn /V /Off >>", "<< /FT /Btn /Ff 65536 >>",
                      "<< /FT /Sig >>", "<< /FT /Sig /V null >>"] {
            XCTAssertEqual(status(form([field], content: "BT (/ByteRange [0 20 31 90]) Tj ET")), .existingForm)
        }
        XCTAssertEqual(status(form(["<< /FT /Tx >>", "<< /FT /Sig /V \(value) >>"])), .existingForm)
        XCTAssertEqual(status(Data("%PDF /ByteRange".utf8)), .incomplete)
    }

    func testPlaceholdersAndInvalidRangesAreNotClassifiedAsSignatures() {
        for entry in ["/Contents <0102>", "/ByteRange [0 20 31 90] /Contents <>",
                      "/ByteRange [0 20 31 90] /Contents <00000000>",
                      "/ByteRange [0 0 0 0] /Contents <0102>",
                      "/ByteRange [0 20 10 20] /Contents <0102>",
                      "/ByteRange [0 20 31 99999] /Contents <0102>"] {
            XCTAssertEqual(status(form(["<< /FT /Sig /V << \(entry) >> >>"])), .existingForm, entry)
        }
    }

    func testPopulatedFieldsInCyclicDeepAndWideTrees() {
        let field = "<< /FT /Sig /V \(value) >>"
        XCTAssertEqual(status(form(["<< /Kids [5 0 R 6 0 R] >>", field])), .populated)
        let chain = (5...45).map { "<< /Kids [\($0 + 1) 0 R] >>" }
        XCTAssertEqual(status(form(chain + [field])), .populated)
        let many = String(repeating: "6 0 R ", count: 10_001)
        XCTAssertEqual(status(form(["<< /Kids [\(many)7 0 R] >>", "<< /FT /Tx >>", field])), .populated)
    }

    func testMultipleByteRangesAndIncompleteTraversal() {
        let field = "<< /FT /Sig /V << /ByteRange [0 20 31 30 80 20] /Contents <0102> >> >>"
        XCTAssertEqual(status(form([field])), .populated)
        let many = String(repeating: "6 0 R ", count: 100_001)
        let pdf = form(["<< /Kids [\(many)7 0 R] >>", "<< /FT /Tx >>", field])
        XCTAssertEqual(status(pdf), .incomplete)
        XCTAssertEqual(status(pdf, format: .attachedASIC), .clear)
        XCTAssertEqual(status(form(["<< /Kids (unreadable) >>"])), .incomplete)
    }

    private func status(_ pdf: Data, format: SigningOutputFormat = .embeddedPAdES)
        -> KeychainXAdESSigningProvider.PriorFieldStatus {
        KeychainXAdESSigningProvider.priorFieldStatus(in: SigningRequest(
            pdfData: pdf, identityID: "synthetic", includeTimestamp: false, tsaURL: nil, outputFormat: format))
    }

    private func form(_ fields: [String], content: String = "",
                      formEntry: String = "/AcroForm << /Fields [5 0 R] >>") -> Data {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R \(formEntry) >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        ] + fields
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
