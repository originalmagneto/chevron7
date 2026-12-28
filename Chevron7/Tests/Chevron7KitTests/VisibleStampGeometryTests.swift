// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
import PDFKit
import AppKit
import Chevron7TestSupport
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
                                   artwork: .nameAndTime)
        return try provider.visibleAppearance(for: spec,
                                              certificateDisplayName: "Test",
                                              qualification: nil,
                                              pdfData: pdfData,
                                              directory: work)
    }

    /// Where the reader sees the engine's field, as a rectangle on the displayed page.
    private func shown(_ field: VisibleSignatureRequest, mediaBox: CGRect, cropBox: CGRect, rotation: Int) -> CGRect {
        let converter = PDFCoordinateConverter()
        let page = CGRect(x: field.originX + mediaBox.minX,
                          y: mediaBox.maxY - field.originY - field.height,
                          width: field.width, height: field.height)
        let place = converter.displayedRect(converter.cropBoxLocalRect(page, cropBox: cropBox),
                                            cropBox: cropBox, pageRotation: rotation)
        let size = converter.displayedSize(of: cropBox, pageRotation: rotation)
        return CGRect(x: place.x * size.width, y: place.y * size.height,
                      width: place.width * size.width, height: place.height * size.height)
    }

    private func assertInsideDisplayedPage(_ rect: CGRect, cropBox: CGRect, rotation: Int,
                                           file: StaticString = #filePath, line: UInt = #line) {
        let page = CGRect(origin: .zero, size: PDFCoordinateConverter().displayedSize(of: cropBox, pageRotation: rotation))
        XCTAssertTrue(page.insetBy(dx: -0.5, dy: -0.5).contains(rect), "\(rect) \(page)", file: file, line: line)
        XCTAssertGreaterThan(rect.width, 8, file: file, line: line)
        XCTAssertGreaterThan(rect.height, 8, file: file, line: line)
    }

    /// The preview lets the mark be smaller than 120 points, so the signed file must too.
    func testASmallMarkIsNotEnlarged() throws {
        let page = CGRect(x: 0, y: 0, width: 600, height: 800)
        let rect = NormalizedRect(x: 0.5, y: 0.5, width: 60.0 / 600, height: 40.0 / 800)
        let field = try appearance(for: makePDF([.init(mediaBox: page)]), pageIndex: 0, rect: rect)
        let place = shown(field, mediaBox: page, cropBox: page, rotation: 0)
        XCTAssertLessThanOrEqual(place.width, 60.5)
        XCTAssertLessThanOrEqual(place.height, 40.5)
        XCTAssertEqual(place.midX, 330, accuracy: 1)
        XCTAssertEqual(place.midY, 420, accuracy: 1)
    }

    func testCropBoxAtAnOffsetKeepsTheChosenPlaceAndSize() throws {
        let media = CGRect(x: 0, y: 0, width: 612, height: 792)
        let cropBox = CGRect(x: 50, y: 60, width: 500, height: 700)
        let pdf = makePDF([PageSpec(cropBox: cropBox)])
        // Bottom left corner of the visible page.
        let rect = NormalizedRect(x: 0.02, y: 0.85, width: 0.3, height: 0.1)

        let field = try appearance(for: pdf, pageIndex: 0, rect: rect)

        XCTAssertEqual(field.page, 1)
        let seen = shown(field, mediaBox: media, cropBox: cropBox, rotation: 0)
        XCTAssertEqual(seen.midX, 0.17 * 500, accuracy: 0.5)
        XCTAssertEqual(seen.midY, 0.90 * 700, accuracy: 0.5)
        XCTAssertEqual(seen.height, 0.1 * 700, accuracy: 0.5)
        XCTAssertEqual(seen.width / seen.height, 420.0 / 260, accuracy: 0.01, "The card keeps its shape.")
        assertInsideDisplayedPage(seen, cropBox: cropBox, rotation: 0)
    }

    func testStampStaysWhereItWasPlacedOnRotatedAndOddlyBoxedPages() throws {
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
            NormalizedRect(x: 0.58, y: 0.80, width: 0.30, height: 0.10),
            NormalizedRect(x: 0.0, y: 0.0, width: 0.4, height: 0.12),
            NormalizedRect(x: 0.7, y: 0.88, width: 0.3, height: 0.12),
        ]
        for index in specs.indices {
            let page = try XCTUnwrap(document.page(at: index))
            let crop = page.bounds(for: .cropBox)
            let size = PDFCoordinateConverter().displayedSize(of: crop, pageRotation: page.rotation)
            for rect in rects {
                let field = try appearance(for: pdf, pageIndex: index, rect: rect)
                XCTAssertEqual(field.page, index + 1)
                let seen = shown(field, mediaBox: page.bounds(for: .mediaBox), cropBox: crop, rotation: page.rotation)
                assertInsideDisplayedPage(seen, cropBox: crop, rotation: page.rotation)
                XCTAssertEqual(seen.midX, (rect.x + rect.width / 2) * size.width, accuracy: 1, "\(index) \(rect)")
                XCTAssertEqual(seen.midY, (rect.y + rect.height / 2) * size.height, accuracy: 1, "\(index) \(rect)")
                XCTAssertGreaterThan(seen.width, seen.height, "The card is upright for the reader.")
            }
        }
    }

    /// The engine draws the picture before the page rotation, so it has to arrive turned back.
    func testThePictureIsTurnedAgainstThePageAndClockwiseByTheChosenAngle() throws {
        let work = makeTemporaryDirectory("mark-angle")
        let store = SignatureAssetStore(applicationSupportRoot: work)
        try FileManager.default.createDirectory(at: store.assetsDirectory, withIntermediateDirectories: true)
        let asset = SignatureAsset(id: UUID(), kind: .png, managedFilename: "a.png")
        try VisualMarkPDF.bluePNG().write(to: store.fileURL(for: asset))
        let renderer = VisibleSignatureRenderer(assetStore: store, cacheRoot: work)
        func bluePart(degrees: Double, page: Int) throws -> (CGPoint, CGSize) {
            let url = try renderer.render(asset: asset, content: .init(signerName: "Test"), signingTime: .now,
                                          rotationDegrees: degrees, pageRotation: page, layout: .compact)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
            var sum = CGPoint.zero, count = 0.0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
                    guard let c = bitmap.colorAt(x: x, y: y), c.alphaComponent > 0.9, c.blueComponent > 0.8,
                          c.redComponent < 0.3, c.greenComponent < 0.3 else { continue }
                    sum.x += CGFloat(x); sum.y += CGFloat(y); count += 1
                }
            }
            XCTAssertGreaterThan(count, 0)
            return (CGPoint(x: sum.x / count / CGFloat(bitmap.pixelsWide), y: sum.y / count / CGFloat(bitmap.pixelsHigh)),
                    CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
        }
        let (upright, size) = try bluePart(degrees: 0, page: 0)
        // y grows downwards in the bitmap. A quarter turn clockwise takes (x, y) to (1 - y, x).
        let (clockwise, turned) = try bluePart(degrees: 90, page: 0)
        XCTAssertEqual(clockwise.x, 1 - upright.y, accuracy: 0.02)
        XCTAssertEqual(clockwise.y, upright.x, accuracy: 0.02)
        XCTAssertEqual(turned.width, size.height, accuracy: 1)
        let (against, _) = try bluePart(degrees: 0, page: 90)
        XCTAssertEqual(against.x, upright.y, accuracy: 0.02)
        XCTAssertEqual(against.y, 1 - upright.x, accuracy: 0.02)
        let (cancelled, _) = try bluePart(degrees: 90, page: 90)
        XCTAssertEqual(cancelled.x, upright.x, accuracy: 0.02)
        XCTAssertEqual(cancelled.y, upright.y, accuracy: 0.02)
    }

    func testStampLargerThanASmallPageShrinksInsteadOfFailing() throws {
        let tiny = CGRect(x: 0, y: 0, width: 100, height: 50)
        let pdf = makePDF([PageSpec(mediaBox: tiny)])

        let field = try appearance(for: pdf, pageIndex: 0,
                                   rect: NormalizedRect(x: 0.5, y: 0.5, width: 0.4, height: 0.4))

        assertInsideDisplayedPage(shown(field, mediaBox: tiny, cropBox: tiny, rotation: 0), cropBox: tiny, rotation: 0)
    }
}
