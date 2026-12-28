// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7TestSupport
import PDFKit
import XCTest
@testable import Chevron7Kit

final class BlankSpaceFinderTests: XCTestCase {
    private let aspect: CGFloat = 380.0 / 132
    private var kept: [PDFDocument] = []

    private func page(size: CGSize = CGSize(width: 595, height: 842), rotation: Int = 0, crop: CGRect? = nil,
                      lines: ClosedRange<CGFloat>? = nil, paper: NSColor? = nil) throws -> PDFPage {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        if let paper { context.setFillColor(paper.cgColor); context.fill(box) }
        context.setFillColor(.black)
        if let lines {
            for y in stride(from: lines.lowerBound, through: lines.upperBound, by: 14) {
                context.fill(CGRect(x: 60, y: y, width: size.width - 120, height: 7))
            }
        }
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        kept.append(document)
        let page = try XCTUnwrap(document.page(at: 0))
        page.rotation = rotation
        if let crop { page.setBounds(crop, for: .cropBox) }
        return page
    }

    private func shown(_ place: BlankSpaceFinder.Place, on page: PDFPage) -> CGRect {
        let crop = page.bounds(for: .cropBox)
        let rect = PDFCoordinateConverter().displayedRect(place.rect, cropBox: crop, pageRotation: page.rotation)
        let size = PDFCoordinateConverter().displayedSize(of: crop, pageRotation: page.rotation)
        return CGRect(x: rect.x * size.width, y: rect.y * size.height, width: rect.width * size.width, height: rect.height * size.height)
    }

    func testUnderTheLastLineOnTheRight() throws {
        let page = try page(lines: 400...760)
        let place = try XCTUnwrap(BlankSpaceFinder().place(on: page, aspect: aspect))
        let rect = shown(place, on: page)
        XCTAssertTrue(place.isFree)
        XCTAssertEqual(rect.width, 220, accuracy: 0.5)
        XCTAssertEqual(rect.width / rect.height, aspect, accuracy: 0.01)
        XCTAssertGreaterThan(rect.minY, 442)
        XCTAssertLessThan(rect.minY, 480)
        XCTAssertGreaterThan(rect.minX, 330)
    }

    func testAScanOnGreyPaper() throws {
        let page = try page(lines: 500...760, paper: NSColor(white: 0.86, alpha: 1))
        let place = try XCTUnwrap(BlankSpaceFinder().place(on: page, aspect: aspect))
        XCTAssertTrue(place.isFree)
        XCTAssertGreaterThan(shown(place, on: page).minY, 342)
    }

    func testAFullPageSaysThatItMayCoverText() throws {
        let page = try page(lines: 20...820)
        let place = try XCTUnwrap(BlankSpaceFinder().place(on: page, aspect: aspect))
        let rect = shown(place, on: page)
        XCTAssertFalse(place.isFree)
        XCTAssertGreaterThan(rect.midX, 297)
        XCTAssertGreaterThan(rect.midY, 700)
        XCTAssertLessThanOrEqual(rect.maxY, 842)
    }

    func testRotatedAndCroppedPagesKeepTheMarkUprightInside() throws {
        for rotation in [90, 180, 270] {
            let page = try page(rotation: rotation, crop: CGRect(x: 30, y: 40, width: 500, height: 700))
            let rect = shown(try XCTUnwrap(BlankSpaceFinder().place(on: page, aspect: aspect)), on: page)
            let size = PDFCoordinateConverter().displayedSize(of: page.bounds(for: .cropBox), pageRotation: rotation)
            XCTAssertEqual(rect.width / rect.height, aspect, accuracy: 0.01, "\(rotation)")
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(rect), "\(rotation)")
        }
    }

    func testAnEmptyFormFieldIsTaken() throws {
        let page = try page(lines: 700...760)
        for y in stride(from: CGFloat(200), to: 700, by: 60) {
            let field = PDFAnnotation(bounds: CGRect(x: 60, y: y, width: 475, height: 30), forType: .widget, withProperties: nil)
            field.widgetFieldType = .text
            page.addAnnotation(field)
        }
        let place = try XCTUnwrap(BlankSpaceFinder().place(on: page, aspect: aspect))
        XCTAssertTrue(place.isFree)
        XCTAssertGreaterThan(shown(place, on: page).minY, 642)
    }

    func testASmallAndAHugePage() throws {
        for size in [CGSize(width: 120, height: 60), CGSize(width: 5000, height: 7000)] {
            let page = try page(size: size)
            let rect = shown(try XCTUnwrap(BlankSpaceFinder().place(on: page, aspect: aspect)), on: page)
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(rect), "\(size)")
        }
    }
}

final class PaperRemoverTests: XCTestCase {
    /// Warm paper with a shadow on one side, a dark table along the left edge and blue ink.
    private func photo(ink: CGColor?, table: Bool = true) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let gradient = try XCTUnwrap(CGGradient(colorsSpace: nil, colors: [
            CGColor(srgbRed: 0.95, green: 0.92, blue: 0.84, alpha: 1), CGColor(srgbRed: 0.68, green: 0.65, blue: 0.58, alpha: 1)
        ] as CFArray, locations: nil))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 900, y: 0), options: [])
        if table {
            context.setFillColor(CGColor(srgbRed: 0.25, green: 0.15, blue: 0.1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 600))
        }
        if let ink {
            context.setStrokeColor(ink)
            context.setLineWidth(8)
            context.setLineJoin(.round)
            context.addLines(between: [CGPoint(x: 300, y: 250), CGPoint(x: 400, y: 380), CGPoint(x: 480, y: 240), CGPoint(x: 700, y: 330)])
            context.strokePath()
        }
        return try XCTUnwrap(context.makeImage())
    }

    func testInkStaysPaperShadowAndTableGo() throws {
        let result = try XCTUnwrap(PaperRemover.ink(from: photo(ink: CGColor(srgbRed: 0.1, green: 0.15, blue: 0.6, alpha: 1))))
        XCTAssertEqual(CGFloat(result.width), 410, accuracy: 40)
        XCTAssertEqual(CGFloat(result.height), 150, accuracy: 40)
        let pixels = try XCTUnwrap(RGBAPicture(result, longestSide: 2000))
        XCTAssertEqual(pixels.bytes[3], 0, "the corner is clear")
        let solid = stride(from: 0, to: pixels.bytes.count, by: 4).filter { pixels.bytes[$0 + 3] > 250 }
        XCTAssertGreaterThan(solid.count, 2000)
        let blue = solid.filter { Int(pixels.bytes[$0 + 2]) > Int(pixels.bytes[$0]) + 60 }
        XCTAssertGreaterThan(Double(blue.count), Double(solid.count) * 0.95)
    }

    func testPaperWithoutInkAndADarkPictureAreNotASignature() throws {
        XCTAssertNil(PaperRemover.ink(from: try photo(ink: nil, table: false)))
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(.black)
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        XCTAssertNil(PaperRemover.ink(from: try XCTUnwrap(context.makeImage())))
    }

    func testDraftShowsBothAndLeavesATransparentPictureAlone() throws {
        let jpeg = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try photo(ink: .black), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let photographed = try SignatureArtworkDraft(data: jpeg as Data)
        XCTAssertNotNil(photographed.withoutPaper)
        XCTAssertEqual(photographed.original.width, 900)
        // The same photograph as Continuity Camera hands it over.
        let pdf = try XCTUnwrap(ImageToPDFConverter.pdf(fromImageData: jpeg as Data))
        XCTAssertNotNil(try SignatureArtworkDraft(data: pdf).withoutPaper)

        var ink = SignatureInk()
        ink.begin(at: CGPoint(x: 10, y: 10))
        XCTAssertFalse(ink.isUsable)
        for step in 1...20 { ink.move(to: CGPoint(x: 10 + step * 8, y: 10 + (step % 2) * 30)) }
        XCTAssertTrue(ink.isUsable)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(ink.image())).representation(using: .png, properties: [:]))
        let drawn = try SignatureArtworkDraft(data: png)
        XCTAssertNil(drawn.withoutPaper)
        XCTAssertThrowsError(try SignatureArtworkDraft(data: Data("nie".utf8)))
        XCTAssertThrowsError(try SignatureArtworkDraft(data: pdf, pageIndex: 4))
    }
}

/// What the row under the document does.
@MainActor
final class VisualSignatureInsertionTests: XCTestCase {
    private var kept: [PDFDocument] = []

    private func makeState(defaults: MemoryUserDefaults = MemoryUserDefaults(), root: URL) throws -> SignaturePlacementState {
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        kept.append(document)
        return SignaturePlacementState(assetStore: SignatureAssetStore(applicationSupportRoot: root), document: document,
                                       defaults: defaults, cacheRoot: root)
    }

    private func picture() throws -> CGImage {
        var ink = SignatureInk()
        ink.begin(at: .zero)
        ink.move(to: CGPoint(x: 90, y: 30))
        return try XCTUnwrap(ink.image())
    }

    func testOneClickInsertsTheLastUsedAndShowsIt() throws {
        let root = makeTemporaryDirectory("insert"), defaults = MemoryUserDefaults()
        let first = try makeState(defaults: defaults, root: root)
        XCTAssertFalse(first.insertLast(), "nothing is saved yet")
        XCTAssertNil(first.placement)
        try first.add(picture())
        let used = try XCTUnwrap(first.selectedAsset)
        XCTAssertEqual(first.placement?.pageIndex, first.pageCount - 1)
        XCTAssertEqual(first.layout, .compact)
        XCTAssertEqual(first.revealRequest, 1)
        _ = try first.assetStore.add(picture())

        let next = try makeState(defaults: defaults, root: root)
        next.setEnabled(true)
        XCTAssertNotNil(next.placement)
        XCTAssertEqual(next.revealRequest, 0, "opening a document leaves the person on its first page")
        next.setEnabled(false)
        XCTAssertNil(next.placement)
        XCTAssertTrue(next.insertLast())
        XCTAssertEqual(next.selectedAsset?.id, used.id)
        XCTAssertEqual(next.revealRequest, 1)
    }

    func testTheOriginalPlaceComesBack() throws {
        let state = try makeState(root: makeTemporaryDirectory("insert"))
        state.selectName()
        let original = try XCTUnwrap(state.placement)
        var moved = original
        moved.pageRect = CGRect(x: 10, y: 10, width: 100, height: 40)
        moved.rotationDegrees = 30
        state.update(placement: moved)
        state.resetPlacement()
        XCTAssertEqual(state.placement, original)
    }

    func testAnotherPageFindsItsOwnPlace() throws {
        let state = try makeState(root: makeTemporaryDirectory("insert"))
        state.selectName()
        guard state.pageCount > 1 else { throw XCTSkip("one page") }
        state.selectPage(0)
        XCTAssertEqual(state.placement?.pageIndex, 0)
        XCTAssertEqual(state.revealRequest, 2)
        state.selectPage(99)
        XCTAssertEqual(state.placement?.pageIndex, state.pageCount - 1)
    }
}
