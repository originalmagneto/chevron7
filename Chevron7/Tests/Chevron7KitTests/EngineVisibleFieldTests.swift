import Foundation
import PDFKit
import XCTest
@testable import Chevron7Kit

/// The check after a PAdES signature with a visible stamp. The layouts follow what DSS
/// writes: a card signature with a qualified timestamp first adds a document timestamp
/// whose field has a zero `/Rect`, rewrites that field in the next revision, then adds
/// the visible signature field.
final class EngineVisibleFieldTests: XCTestCase {
    private func field(_ number: Int, rect: String, rectFirst: Bool = false) -> String {
        let rectLine = "/Rect [\(rect)]\n"
        return "\(number) 0 obj\n<<\n" + (rectFirst ? rectLine : "")
            + "/FT /Sig\n/Type /Annot\n/Subtype /Widget\n/F 132\n/T (Signature\(number))\n"
            + "/V \(number + 1) 0 R\n/P 1 0 R\n" + (rectFirst ? "" : rectLine)
            + "/AP <<\n/N \(number + 2) 0 R\n>>\n>>\nendobj\n"
    }

    private func pdf(_ objects: String...) -> Data {
        Data(("%PDF-1.7\n1 0 obj\n<< /Type /Page >>\nendobj\n" + objects.joined() + "%%EOF\n").utf8)
    }

    private let source = Data("%PDF-1.7\n1 0 obj\n<< /Type /Page >>\nendobj\n%%EOF\n".utf8)
    private let zero = "0.0 0.0 0.0 0.0"
    private let visible = "100.0 171.88977 380.0 341.88977"

    func testVisibleFieldAfterADocumentTimestampCounts() {
        let signed = pdf(field(16, rect: zero), field(16, rect: zero), field(20, rect: visible))
        XCTAssertTrue(EngineBridgeSigningProvider.addsVisibleSignatureField(signed: signed, source: source))
    }

    func testOnlyInvisibleFieldsAreReported() {
        let signed = pdf(field(16, rect: zero), field(20, rect: "0 0 0 0"))
        XCTAssertFalse(EngineBridgeSigningProvider.addsVisibleSignatureField(signed: signed, source: source))
    }

    func testRectBeforeTheFieldTypeCounts() {
        let signed = pdf(field(20, rect: visible, rectFirst: true))
        XCTAssertTrue(EngineBridgeSigningProvider.addsVisibleSignatureField(signed: signed, source: source))
    }

    func testAnEarlierVisibleSignatureIsNotTakenForTheNewOne() {
        let earlier = pdf(field(10, rect: visible))
        let invisibleAdded = pdf(field(10, rect: visible), field(16, rect: zero))
        let visibleAdded = pdf(field(10, rect: visible), field(16, rect: zero), field(20, rect: visible))
        XCTAssertFalse(EngineBridgeSigningProvider.addsVisibleSignatureField(signed: invisibleAdded, source: earlier))
        XCTAssertTrue(EngineBridgeSigningProvider.addsVisibleSignatureField(signed: visibleAdded, source: earlier))
    }

    func testANewerRevisionOfTheSameFieldWins() {
        let hidden = pdf(field(20, rect: visible), field(20, rect: zero))
        XCTAssertEqual(EngineBridgeSigningProvider.visibleSignatureFieldCount(in: hidden), 0)
    }

    func testReplacingAVisibleFieldInALaterRevisionDoesNotIncreaseTheCount() {
        let prefix = String(repeating: "% scan data\n", count: 512)
        let original = field(16, rect: visible)
        let earlier = pdf(prefix, original)
        let replaced = pdf(prefix, original, field(16, rect: zero), field(20, rect: visible))
        XCTAssertFalse(EngineBridgeSigningProvider.addsVisibleSignatureField(signed: replaced, source: earlier))
    }

    func testFieldsAfterABinaryScanKeepRevisionAndGenerationIdentity() {
        var data = Data(repeating: 0xFE, count: 16_384)
        data.append(Data(field(16, rect: visible, rectFirst: true).utf8))
        data.append(Data(field(16, rect: zero).utf8))
        data.append(Data("16 1 obj\n<< /FT/Sig /Rect [\(visible)] >>\nendobj\n".utf8))
        data.append(Data("17 0 obj\n<< /FT /Tx /Rect [\(visible)] >>\nendobj\n".utf8))
        data.append(Data(field(20, rect: visible).utf8))
        XCTAssertEqual(EngineBridgeSigningProvider.visibleSignatureFieldCount(in: data.dropFirst(7)), 2)
    }

    func testHeaderCutByTheLookbackOrFartherAwayKeepsTheWholeObjectNumber() {
        let header = "123456 0 obj\n<< "
        for distance in [4095, 4096, 4097, 8192] {
            var data = Data(repeating: 0xFF, count: 8192)
            data.append(Data(header.utf8))
            data.append(Data(repeating: 32, count: distance - header.utf8.count))
            data.append(Data("/FT /Sig /Rect [\(visible)] >>\nendobj\n".utf8))
            XCTAssertEqual(EngineBridgeSigningProvider.visibleSignatureFieldCount(in: data), 1)
            data.append(Data(field(123456, rect: zero).utf8))
            XCTAssertEqual(EngineBridgeSigningProvider.visibleSignatureFieldCount(in: data), 0)
        }
    }

    func testAnEarlyNonSignatureFieldDoesNotHideLaterWidgetsOrInventOne() {
        var bytes = Data("4 0 obj << /FT /Tx /Rect [\(visible)] >> endobj\n".utf8)
        bytes.append(Data(repeating: 0x80, count: 8192))
        XCTAssertEqual(EngineBridgeSigningProvider.visibleSignatureFieldCount(in: bytes), 0)
        bytes.append(Data("\n21 0 obj\n<< /FT /Sig /FT /Sig /Rect [\(visible)] >> endobj".utf8))
        XCTAssertEqual(EngineBridgeSigningProvider.visibleSignatureFieldCount(in: bytes), 1)
    }

    func testPDFKitSeesASignatureWidget() throws {
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        let page = try XCTUnwrap(document.page(at: 0))
        let widget = PDFAnnotation(bounds: CGRect(x: 100, y: 170, width: 280, height: 170),
                                   forType: .widget, withProperties: nil)
        widget.widgetFieldType = .signature
        page.addAnnotation(widget)
        let data = try XCTUnwrap(document.dataRepresentation())
        let blank = try XCTUnwrap({ let d = PDFDocument(); d.insert(PDFPage(), at: 0); return d.dataRepresentation() }())
        XCTAssertTrue(EngineBridgeSigningProvider.addsVisibleSignatureField(signed: data, source: blank))
    }
}
