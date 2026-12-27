// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import Chevron7Kit

final class StampAppearanceTests: XCTestCase {
    func testIncrementalAppearanceOffsetsAndRendering() async throws {
        let size = CGSize(width: 595, height: 842)
        let source = TestPDFBuilder.build(pages: [(size, { _, _ in }), (size, { _, _ in })])
        let name = DER.sequence([DER.tlv(0x31, DER.sequence([DER.oid("2.5.4.3"), DER.tlv(0x0C, Data("Test".utf8))]))])
        let certificate = DER.sequence([DER.sequence([DER.integer(42), name])])
        let signer = RawSigner(signatureMethodURI: RawSigner.rsaMethod, isRSA: true) { _ in Data(repeating: 1, count: 256) }
        let graphic = try redGraphic()
        for (requested, image) in [(false, nil), (true, nil), (true, Data([1, 2, 3])), (true, graphic)] {
            let stamp = requested ? VisualStampSpec(
                fullName: "Test", timestamp: Date(timeIntervalSince1970: 1_700_000_000), pageIndex: 1,
                normalizedRect: .init(x: 0.1, y: 0.1, width: 0.4, height: 0.2), artwork: image.map { .picture($0) } ?? .nameAndTime) : nil
            let signed = try await PAdESSigner().sign(
                pdf: source, certificateDER: certificate, signer: signer,
                includeTimestamp: false, tsaURL: nil, stamp: stamp)
            XCTAssertTrue(signed.starts(with: source))
            try Self.checkOffsets(signed)
            let revision = signed.dropFirst(source.count)
            XCTAssertEqual(revision.range(of: Data("/Im0 Do".utf8)) != nil, image == graphic)
            let pdf = try XCTUnwrap(PDFDocument(data: signed))
            XCTAssertEqual(pdf.pageCount, 2)
            let page = try XCTUnwrap(pdf.page(at: requested ? 1 : 0))
            XCTAssertEqual(page.annotations.count, 1)
            XCTAssertEqual(page.annotations.first?.bounds.isEmpty, !requested)
            let context = try canvas(width: 595, height: 842)
            page.draw(with: .mediaBox, to: context)
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let painted = stride(from: 0, to: 595 * 842 * 4, by: 4).filter { pixels[$0 + 1] < 160 && pixels[$0 + 3] > 0 }
            XCTAssertEqual(painted.isEmpty, !requested)
            XCTAssertEqual(painted.contains { pixels[$0] > 160 && pixels[$0 + 2] < 110 }, image == graphic)
        }
    }

    static func checkOffsets(_ pdf: Data) throws {
        let root = try XCTUnwrap(PDFObjectScanner.rootObjectNumber(in: pdf))
        let lines = String(decoding: pdf[root.xrefOffset...], as: UTF8.self).split(separator: "\n")
        var cursor = 1
        while cursor < lines.count, lines[cursor] != "trailer" {
            let header = lines[cursor].split(separator: " ").compactMap { Int($0) }
            guard header.count == 2, cursor + header[1] < lines.count else { return XCTFail("Invalid xref") }
            cursor += 1
            for number in header[0]..<(header[0] + header[1]) {
                let offset = try XCTUnwrap(Int(lines[cursor].prefix(10)))
                XCTAssertTrue(pdf.dropFirst(offset).starts(with: "\(number) 0 obj".utf8))
                cursor += 1
            }
        }
        XCTAssertGreaterThan(cursor, 1)
    }

    private func canvas(width: Int, height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                               bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func redGraphic() throws -> Data {
        let image = try canvas(width: 32, height: 20)
        image.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.85)
        image.fill(CGRect(x: 0, y: 0, width: 16, height: 20))
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(image.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }
}
