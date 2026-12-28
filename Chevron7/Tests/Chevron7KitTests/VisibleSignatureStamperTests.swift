// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import PDFKit
import XCTest
import Chevron7TestSupport
@testable import Chevron7Kit

/// Synthetic pages with one line of text, a filled field, a ticked box and a yellow note.
enum VisualMarkPDF {
    static let mark = CGColor(red: 0, green: 0, blue: 1, alpha: 1)

    static func page(rotation: Int = 0, crop: CGRect? = nil, _ add: (PDFPage) -> Void = { _ in }) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.build(pages: [
            (CGSize(width: 595, height: 842), TestPDFBuilder.text("Predmet zmluvy", at: CGPoint(x: 90, y: 700)))
        ])))
        let page = try XCTUnwrap(document.page(at: 0))
        let field = PDFAnnotation(bounds: CGRect(x: 90, y: 400, width: 200, height: 24), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "meno"
        field.widgetStringValue = "VYPLNENE POLE"
        page.addAnnotation(field)
        let box = PDFAnnotation(bounds: CGRect(x: 320, y: 400, width: 20, height: 20), forType: .widget, withProperties: nil)
        box.widgetFieldType = .button
        box.widgetControlType = .checkBoxControl
        box.fieldName = "ano"
        box.buttonWidgetState = .onState
        page.addAnnotation(box)
        let note = PDFAnnotation(bounds: CGRect(x: 90, y: 340, width: 200, height: 30), forType: .freeText, withProperties: nil)
        note.contents = "POZNAMKA"
        note.color = .yellow
        page.addAnnotation(note)
        add(page)
        page.rotation = rotation
        if let crop { page.setBounds(crop, for: .cropBox) }
        return try XCTUnwrap(document.dataRepresentation())
    }

    /// A solid blue square that fills its place, easy to find in a rendering.
    static func bluePNG(_ size: CGSize = CGSize(width: 300, height: 300)) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(mark)
        context.fill(CGRect(origin: .zero, size: size))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
            .representation(using: .png, properties: [:]))
    }

    /// Bounds of the blue pixels as a fraction of the displayed page, from its top left.
    static func blueBounds(_ data: Data, page index: Int = 0) throws -> CGRect {
        let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: index))
        let box = page.bounds(for: .cropBox)
        let width = Int(box.width), height = Int(box.height)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        page.draw(with: .cropBox, to: context)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var found = CGRect.null
        for y in 0..<height {
            for x in 0..<width where bytes[(y * width + x) * 4] < 60 && bytes[(y * width + x) * 4 + 1] < 60
                && bytes[(y * width + x) * 4 + 2] > 180 {
                found = found.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return found.isNull ? .null : CGRect(x: found.minX / box.width, y: found.minY / box.height,
                                             width: found.width / box.width, height: found.height / box.height)
    }
}

final class VisibleSignatureStamperTests: XCTestCase {
    private func stamp(_ rect: NormalizedRect = NormalizedRect(x: 0.55, y: 0.8, width: 0.32, height: 0.1),
                       page: Int = 0, artwork: VisualMarkArtwork = .nameAndTime, turned: Double = 0,
                       layout: VisibleSignatureLayout = .compact) -> VisibleSignatureStamper.StampData {
        .init(fullName: "Jana Vzorová", timestamp: Date(timeIntervalSince1970: 1_700_000_000), pageIndex: page,
              normalizedRect: rect, artwork: artwork, rotationDegrees: turned, layout: layout)
    }

    private func text(_ data: Data) -> String { PDFDocument(data: data)?.string ?? "" }

    func testFilledFieldsAndNotesStayVisibleOnEveryRotationAndCrop() throws {
        for rotation in [0, 90, 180, 270] {
            for crop in [nil, CGRect(x: 40, y: 60, width: 500, height: 720)] {
                let source = try VisualMarkPDF.page(rotation: rotation, crop: crop)
                // `stamped` compares the rendered pages itself and throws on a difference.
                let result = try VisibleSignatureStamper().stamped(source, stamp: stamp(), includeTimestamp: true)
                // PDFKit wraps the upright note on a sideways page, so its word is in pieces there.
                let words = ["Predmet zmluvy", "VYPLNENE POLE"] + (rotation % 180 == 0 ? ["POZNAMKA"] : [])
                for expected in words {
                    XCTAssertTrue(text(result).contains(expected), "\(expected) \(rotation) \(crop.debugDescription)")
                }
                let page = try XCTUnwrap(PDFDocument(data: result)?.page(at: 0))
                let shown = PDFCoordinateConverter().displayedSize(
                    of: crop ?? CGRect(x: 0, y: 0, width: 595, height: 842), pageRotation: rotation)
                XCTAssertEqual(page.bounds(for: .cropBox).size, shown)
            }
        }
    }

    @MainActor
    func testTheMarkLandsWhereThePreviewShowsIt() throws {
        let blue = try VisualMarkPDF.bluePNG()
        for rotation in [0, 90, 180, 270] {
            let crop = CGRect(x: 40, y: 60, width: 500, height: 720)
            let source = try VisualMarkPDF.page(rotation: rotation, crop: crop)
            // The place as the overlay keeps it: crop-local, before the rotation.
            let local = CGRect(x: 300, y: 90, width: 120, height: 100)
            let place = PDFCoordinateConverter().displayedRect(local, cropBox: crop, pageRotation: rotation)
            let result = try VisibleSignatureStamper().stamped(
                source, stamp: stamp(place, artwork: .picture(blue)), includeTimestamp: false)

            // PDFView converts the same rectangle for the preview.
            let view = PDFView(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
            view.displayMode = .singlePage
            view.displaysPageBreaks = false
            let document = try XCTUnwrap(PDFDocument(data: source))
            view.document = document
            let page = try XCTUnwrap(document.page(at: 0))
            let sheet = view.convert(page.bounds(for: .cropBox), from: page)
            let shown = view.convert(local.offsetBy(dx: crop.minX, dy: crop.minY), from: page)
            let expected = CGRect(x: (shown.minX - sheet.minX) / sheet.width,
                                  y: (sheet.maxY - shown.maxY) / sheet.height,
                                  width: shown.width / sheet.width, height: shown.height / sheet.height)
            XCTAssertEqual(place.x, expected.minX, accuracy: 0.01, "\(rotation)")
            XCTAssertEqual(place.y, expected.minY, accuracy: 0.01, "\(rotation)")
            let found = try VisualMarkPDF.blueBounds(result)
            XCTAssertTrue(expected.insetBy(dx: -0.01, dy: -0.01).contains(found), "\(rotation) \(found) \(expected)")
            XCTAssertGreaterThan(found.width * found.height, 0.05 * expected.width * expected.height)
        }
    }

    func testTheTwoGeometryConversionsAreInverse() {
        let crop = CGRect(x: 40, y: 60, width: 500, height: 720)
        let local = CGRect(x: 30, y: 200, width: 220, height: 76)
        for rotation in [0, 90, 180, 270, -90, 450] {
            let converter = PDFCoordinateConverter()
            let shown = converter.displayedRect(local, cropBox: crop, pageRotation: rotation)
            let back = converter.cropBoxLocalRect(displayed: shown, cropBox: crop, pageRotation: rotation)
            XCTAssertEqual(back.minX, local.minX, accuracy: 0.001)
            XCTAssertEqual(back.minY, local.minY, accuracy: 0.001)
            XCTAssertEqual(back.width, local.width, accuracy: 0.001)
            XCTAssertEqual(back.height, local.height, accuracy: 0.001)
        }
    }

    /// The guard behind every stamped page: it must see a lost value and a pale highlight.
    func testTheComparisonSeesLostContentAndIgnoresNothingElse() throws {
        func page(_ data: Data) throws -> (PDFDocument, PDFPage) {
            let document = try XCTUnwrap(PDFDocument(data: data))
            return (document, try XCTUnwrap(document.page(at: 0)))
        }
        let whole = try page(VisualMarkPDF.page())
        for lost in ["Widget", "FreeText"] {
            let other = try page(VisualMarkPDF.page())
            let gone = try XCTUnwrap(other.1.annotations.first { $0.type == lost })
            other.1.removeAnnotation(gone)
            XCTAssertFalse(VisibleSignatureStamper.looksTheSame(whole.1, other.1, except: .null), lost)
            XCTAssertTrue(VisibleSignatureStamper.looksTheSame(whole.1, other.1, except: gone.bounds), lost)
        }
        let marked = try page(VisualMarkPDF.page { page in
            let highlight = PDFAnnotation(bounds: CGRect(x: 90, y: 696, width: 80, height: 16), forType: .highlight, withProperties: nil)
            highlight.color = NSColor.yellow.withAlphaComponent(0.4)
            page.addAnnotation(highlight)
        })
        XCTAssertFalse(VisibleSignatureStamper.looksTheSame(whole.1, marked.1, except: .null))
        XCTAssertTrue(VisibleSignatureStamper.looksTheSame(whole.1, whole.1, except: .null))
    }

    func testTheCardHasATransparentBackground() throws {
        let source = TestPDFBuilder.build(pages: [
            (CGSize(width: 595, height: 842), { context, _ in
                context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 595, height: 842))
            })
        ])
        let result = try VisibleSignatureStamper().stamped(
            source, stamp: stamp(NormalizedRect(x: 0, y: 0.35, width: 1, height: 0.3)), includeTimestamp: false)
        let page = try XCTUnwrap(PDFDocument(data: result)?.page(at: 0))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(page.thumbnail(
            of: CGSize(width: 595, height: 842), for: .cropBox).tiffRepresentation)))
        var red = 0, all = 0
        for y in stride(from: bitmap.pixelsHigh * 2 / 5, to: bitmap.pixelsHigh * 3 / 5, by: 5) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 5) {
                all += 1
                if let color = bitmap.colorAt(x: x, y: y), color.redComponent > 0.8, color.blueComponent < 0.3 { red += 1 }
            }
        }
        XCTAssertGreaterThan(Double(red) / Double(all), 0.7, "An opaque card would hide the page.")
    }

    func testHiddenTextAndAttachmentsAreRefusedBeforeAnythingIsDrawn() throws {
        let note = try VisualMarkPDF.page { page in
            let icon = PDFAnnotation(bounds: CGRect(x: 320, y: 340, width: 24, height: 24), forType: .text, withProperties: nil)
            icon.contents = "Skryty text"
            page.addAnnotation(icon)
        }
        XCTAssertThrowsError(try VisibleSignatureStamper().stamped(note, stamp: stamp(), includeTimestamp: false)) {
            XCTAssertEqual($0 as? VisualMarkError, .obstacle(.comments))
        }
        let attached = try EmbeddedFileService().embed(
            .init(fileName: "faktura.xml", mimeType: "text/xml", data: Data("<a/>".utf8)),
            into: TestPDFBuilder.singlePageWhitePDF())
        XCTAssertThrowsError(try VisibleSignatureStamper().stamped(attached, stamp: stamp(), includeTimestamp: false)) {
            XCTAssertEqual($0 as? VisualMarkError, .obstacle(.attachments))
        }
        XCTAssertNil(VisualMarkObstacle.inspect(try XCTUnwrap(PDFDocument(data: try VisualMarkPDF.page()))))
    }

    func testWebLinksStay() throws {
        for rotation in [0, 90] {
            let source = try VisualMarkPDF.page(rotation: rotation) { page in
                let link = PDFAnnotation(bounds: CGRect(x: 90, y: 696, width: 100, height: 20), forType: .link, withProperties: nil)
                link.url = URL(string: "https://example.com/zmluva")
                page.addAnnotation(link)
            }
            let result = try VisibleSignatureStamper().stamped(source, stamp: stamp(), includeTimestamp: false)
            let page = try XCTUnwrap(PDFDocument(data: result)?.page(at: 0))
            let link = try XCTUnwrap(page.annotations.first { $0.type == "Link" })
            XCTAssertEqual(link.url?.absoluteString ?? (link.action as? PDFActionURL)?.url?.absoluteString,
                           "https://example.com/zmluva")
            let expected = rotation == 0 ? CGRect(x: 90, y: 696, width: 100, height: 20)
                : CGRect(x: 696, y: 595 - 190, width: 20, height: 100)
            XCTAssertEqual(link.bounds.midX, expected.midX, accuracy: 1)
            XCTAssertEqual(link.bounds.midY, expected.midY, accuracy: 1)
        }
    }

    func testAMissingPageOrPictureNeverPassesAsStamped() throws {
        let source = TestPDFBuilder.singlePageWhitePDF()
        XCTAssertThrowsError(try VisibleSignatureStamper().stamped(source, stamp: stamp(page: 4), includeTimestamp: false))
        XCTAssertThrowsError(try VisibleSignatureStamper().stamped(Data("nie pdf".utf8), stamp: stamp(), includeTimestamp: false))
        XCTAssertThrowsError(try VisibleSignatureStamper().stamped(
            source, stamp: stamp(artwork: .picture(Data([1, 2, 3]))), includeTimestamp: false))
        XCTAssertThrowsError(try VisibleSignatureStamper().stamped(
            source, stamp: stamp(NormalizedRect(x: 2, y: 2, width: 0.1, height: 0.1)), includeTimestamp: false))
    }
}

@MainActor
final class SignaturePlacementChoiceTests: XCTestCase {
    private func makeState(defaults: MemoryUserDefaults = MemoryUserDefaults()) throws -> (SignaturePlacementState, SignatureAsset, URL) {
        let root = makeTemporaryDirectory("mark-choice")
        let store = SignatureAssetStore(applicationSupportRoot: root)
        let file = root.appending(path: "podpis.png")
        try VisualMarkPDF.bluePNG().write(to: file)
        let asset = try store.importPNG(file)
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        retained.append(document)
        return (SignaturePlacementState(assetStore: store, document: document, defaults: defaults, cacheRoot: root), asset, root)
    }
    private var retained: [PDFDocument] = []

    /// The reported defect: the switch alone gave a place, and the PDF an unannounced box.
    func testTheSwitchAloneDrawsNothing() throws {
        let (state, _, _) = try makeState()
        state.setEnabled(true)
        XCTAssertFalse(state.isEnabled)
        XCTAssertNil(state.placement)
        XCTAssertNil(state.artwork)
        XCTAssertNil(state.cardPreview)
    }

    func testNameAndTimeIsAnExplicitChoiceThatStays() throws {
        let defaults = MemoryUserDefaults()
        let (state, asset, root) = try makeState(defaults: defaults)
        state.selectName()
        XCTAssertEqual(state.artwork, .nameAndTime)
        XCTAssertNotNil(state.cardPreview)
        XCTAssertNotNil(state.placement)
        let next = SignaturePlacementState(assetStore: state.assetStore, document: state.document,
                                           defaults: defaults, cacheRoot: root)
        XCTAssertTrue(next.usesName)
        XCTAssertNil(next.placement)
        next.setEnabled(true)
        XCTAssertNotNil(next.placement)

        next.select(asset)
        XCTAssertFalse(next.usesName)
        guard case .picture = next.artwork else { return XCTFail("picture") }
    }

    /// The buttons follow the page as displayed, keep the shape and stay on the page.
    func testButtonsMoveAndResizeOnTheDisplayedPage() throws {
        for rotation in [0, 90, 180, 270] {
            let (state, asset, _) = try makeState()
            let document = try XCTUnwrap(state.document)
            state.select(asset)
            state.selectPage(0)
            let page = try XCTUnwrap(document.page(at: try XCTUnwrap(state.placement).pageIndex))
            page.rotation = rotation
            state.resetPlacement()
            state.selectPage(0)
            let crop = page.bounds(for: .cropBox), converter = PDFCoordinateConverter()
            let size = converter.displayedSize(of: crop, pageRotation: rotation)
            func shown() throws -> CGRect {
                let place = converter.displayedRect(try XCTUnwrap(state.placement).pageRect, cropBox: crop, pageRotation: rotation)
                return CGRect(x: place.x * size.width, y: place.y * size.height,
                              width: place.width * size.width, height: place.height * size.height)
            }
            for _ in 0..<200 { state.move(right: -8, down: -8) }
            XCTAssertEqual(try shown().minX, 0, accuracy: 0.01, "\(rotation)")
            XCTAssertEqual(try shown().minY, 0, accuracy: 0.01, "\(rotation)")
            XCTAssertFalse(state.isAutomatic)
            let before = try shown()
            state.move(right: 16, down: 24)
            XCTAssertEqual(try shown().minX, before.minX + 16, accuracy: 0.01, "\(rotation)")
            XCTAssertEqual(try shown().minY, before.minY + 24, accuracy: 0.01, "\(rotation)")

            let shape = before.width / before.height
            for _ in 0..<60 { state.resize(by: 0.9) }
            XCTAssertGreaterThanOrEqual(try shown().width, PDFCoordinateConverter.minimumPlacementSize.width - 0.01)
            XCTAssertGreaterThanOrEqual(try shown().height, PDFCoordinateConverter.minimumPlacementSize.height - 0.01)
            XCTAssertEqual(try shown().width / shown().height, shape, accuracy: 0.01)
            for _ in 0..<60 { state.resize(by: 1.1) }
            XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01).contains(try shown()), "\(rotation)")
            XCTAssertEqual(try shown().width / shown().height, shape, accuracy: 0.01)
        }
    }

    func testAPictureThatDisappearedDrawsNothing() throws {
        let defaults = MemoryUserDefaults()
        let (state, asset, root) = try makeState(defaults: defaults)
        state.select(asset)
        try FileManager.default.removeItem(at: state.artworkURL(for: asset))
        let next = SignaturePlacementState(assetStore: state.assetStore, document: state.document,
                                           defaults: defaults, cacheRoot: root)
        next.setEnabled(true)
        XCTAssertNil(next.placement)
        XCTAssertNil(next.artwork)
    }

    func testAnotherPictureKeepsThePlace() throws {
        let (state, asset, _) = try makeState()
        state.selectName()
        var place = try XCTUnwrap(state.placement)
        place.pageIndex = 0
        place.pageRect.origin = CGPoint(x: 40, y: 50)
        state.update(placement: place)
        state.select(asset)
        XCTAssertEqual(state.placement?.pageIndex, 0)
        XCTAssertEqual(state.placement?.pageRect.minY ?? 0, 50, accuracy: 1)
    }
}
