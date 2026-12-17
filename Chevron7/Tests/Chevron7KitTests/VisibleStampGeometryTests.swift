// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
import PDFKit
@testable import Chevron7Kit

/// The relative stamp rectangle a batch sends must land on the visible page of every
/// document, whatever its crop box, media box or rotation. Synthetic pages only.
final class VisibleStampGeometryTests: XCTestCase {
    private struct PageSpec {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        var cropBox: CGRect?
        var rotation = 0
    }

    private func makePDF(_ pages: [PageSpec]) -> Data {
        let document = PDFDocument()
        for (index, spec) in pages.enumerated() {
            let page = PDFPage()
            page.setBounds(spec.mediaBox, for: .mediaBox)
            page.setBounds(spec.cropBox ?? spec.mediaBox, for: .cropBox)
            page.rotation = spec.rotation
            document.insert(page, at: index)
        }
        return document.dataRepresentation() ?? Data()
    }

    private func appearance(
        for pdfData: Data,
        pageIndex: Int,
        rect: NormalizedRect
    ) throws -> VisibleSignatureRequest {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("stamp-geometry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: work) }
        let provider = EngineBridgeSigningProvider(renderer: VisibleSignatureRenderer(cacheRoot: work))
        let spec = VisualStampSpec(fullName: "Test Testovský",
                                   timestamp: Date(timeIntervalSince1970: 1_800_000_000),
                                   pageIndex: pageIndex,
                                   normalizedRect: rect,
                                   imagePNG: Data())
        return try provider.visibleAppearance(for: spec,
                                              certificateDisplayName: "Test",
                                              qualification: nil,
                                              pdfData: pdfData,
                                              directory: work)
    }

    /// DSS fields are measured from the top left of the page as displayed.
    private func assertInsideDisplayedPage(
        _ field: VisibleSignatureRequest,
        cropBox: CGRect,
        rotation: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let displayed = rotation % 180 == 0
            ? cropBox.size : CGSize(width: cropBox.height, height: cropBox.width)
        XCTAssertGreaterThanOrEqual(field.originX, -0.5, file: file, line: line)
        XCTAssertGreaterThanOrEqual(field.originY, -0.5, file: file, line: line)
        XCTAssertLessThanOrEqual(field.originX + field.width, displayed.width + 0.5, file: file, line: line)
        XCTAssertLessThanOrEqual(field.originY + field.height, displayed.height + 0.5, file: file, line: line)
        XCTAssertGreaterThan(field.width, 8, file: file, line: line)
        XCTAssertGreaterThan(field.height, 8, file: file, line: line)
    }

    func testCropBoxAtAnOffsetKeepsTheChosenPlaceAndSize() throws {
        let cropBox = CGRect(x: 50, y: 60, width: 500, height: 700)
        let pdf = makePDF([PageSpec(cropBox: cropBox)])
        // Bottom left corner of the visible page.
        let rect = NormalizedRect(x: 0.02, y: 0.85, width: 0.3, height: 0.1)

        let field = try appearance(for: pdf, pageIndex: 0, rect: rect)

        XCTAssertEqual(field.page, 1)
        XCTAssertEqual(field.originX, 0.02 * 500, accuracy: 0.5)
        XCTAssertEqual(field.originY, 0.85 * 700, accuracy: 0.5)
        XCTAssertEqual(field.width, 0.3 * 500, accuracy: 0.5)
        XCTAssertEqual(field.height, 0.1 * 700, accuracy: 0.5)
        assertInsideDisplayedPage(field, cropBox: cropBox, rotation: 0)
    }

    func testStampStaysOnRotatedAndOddlyBoxedPages() throws {
        let specs = [
            PageSpec(rotation: 90),
            PageSpec(rotation: 180),
            PageSpec(rotation: 270),
            PageSpec(mediaBox: CGRect(x: 0, y: 0, width: 842, height: 595)),
            PageSpec(mediaBox: CGRect(x: 0, y: 0, width: 612, height: 792),
                     cropBox: CGRect(x: 36, y: 36, width: 540, height: 720),
                     rotation: 90),
            PageSpec(mediaBox: CGRect(x: -100, y: -50, width: 700, height: 900)),
        ]
        let pdf = makePDF(specs)
        let document = try XCTUnwrap(PDFDocument(data: pdf))
        let rects = [
            NormalizedRect(x: 0.58, y: 0.80, width: 0.30, height: 0.09),
            NormalizedRect(x: 0.0, y: 0.0, width: 0.4, height: 0.12),
            NormalizedRect(x: 0.7, y: 0.9, width: 0.3, height: 0.1),
        ]
        for index in specs.indices {
            let page = try XCTUnwrap(document.page(at: index))
            for rect in rects {
                let field = try appearance(for: pdf, pageIndex: index, rect: rect)
                XCTAssertEqual(field.page, index + 1)
                assertInsideDisplayedPage(field,
                                          cropBox: page.bounds(for: .cropBox),
                                          rotation: page.rotation)
            }
        }
    }

    func testStampLargerThanASmallPageShrinksInsteadOfFailing() throws {
        let tiny = CGRect(x: 0, y: 0, width: 100, height: 50)
        let pdf = makePDF([PageSpec(mediaBox: tiny)])

        let field = try appearance(for: pdf, pageIndex: 0,
                                   rect: NormalizedRect(x: 0.5, y: 0.5, width: 0.4, height: 0.4))

        assertInsideDisplayedPage(field, cropBox: tiny, rotation: 0)
    }
}
