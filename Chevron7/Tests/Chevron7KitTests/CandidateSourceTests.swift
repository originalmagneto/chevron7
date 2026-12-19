// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import PDFKit
@testable import Chevron7Kit

final class CandidateSourceTests: XCTestCase {
    private func renderedContractPage() throws -> CGImage {
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        let page = try XCTUnwrap(document.page(at: 0))
        return try XCTUnwrap(BuiltInVisionProvider.render(page: page, targetWidth: 760)?.cgImage)
    }

    /// Renders page 0 once and computes its exclusions, mirroring the shared
    /// render pass LayeredDetectionProvider performs.
    private func preparedContractPage() throws -> PreparedPage {
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        let page = try XCTUnwrap(document.page(at: 0))
        let rendered = try XCTUnwrap(BuiltInVisionProvider.render(page: page, targetWidth: 760))
        let box = TestUncheckedSendable(rendered)
        return awaitAsync { () -> TestUncheckedSendable<PreparedPage> in
            let exclusions = await BuiltInVisionProvider.visionExclusionBoxes(cgImage: box.value.cgImage)
            return TestUncheckedSendable(PreparedPage(pageIndex: 0, pixels: box.value.pixels,
                                                      image: box.value.cgImage, exclusions: exclusions))
        }.value
    }

    func testBuiltInSourceConvertsElementsToHintedCandidatesAndPassesBarcodesThrough() throws {
        let prepared = try preparedContractPage()
        let result = BuiltInCandidateSource().candidates(on: prepared)
        XCTAssertFalse(result.candidates.isEmpty, "Vstavaný detektor má vrátiť aspoň jedného kandidáta")
        XCTAssertTrue(result.candidates.allSatisfy { $0.sources == [.builtIn] && $0.kindHint != nil })
        XCTAssertTrue(result.passthrough.allSatisfy { $0.kind == .other })
        // One passthrough element per barcode, exactly as the frozen provider emits.
        let barcodes = result.passthrough.filter { $0.verbalDescription == "Čiarový kód / QR (notárska pripojka)" }
        XCTAssertEqual(barcodes.count, prepared.exclusions.barcodeBoxes.count)
        XCTAssertTrue(barcodes.allSatisfy { !$0.detectedByAI && $0.confidence == 0.9 && $0.reviewState == .pending })
    }

    func testBarcodeExclusionsPassThroughExactlyLikeFrozenProvider() throws {
        let base = try preparedContractPage()
        let barcodeBox = NormalizedRect(x: 0.1, y: 0.8, width: 0.2, height: 0.1)
        var exclusions = base.exclusions
        exclusions.barcodeBoxes = [barcodeBox]
        let prepared = PreparedPage(pageIndex: base.pageIndex, pixels: base.pixels,
                                    image: base.image, exclusions: exclusions)

        let result = BuiltInCandidateSource().candidates(on: prepared)
        let barcodePassthroughs = result.passthrough.filter { $0.boundingBox == barcodeBox }
        XCTAssertEqual(barcodePassthroughs.count, 1)
        let element = try XCTUnwrap(barcodePassthroughs.first)
        XCTAssertEqual(element.kind, .other)
        XCTAssertEqual(element.boundingBox, barcodeBox)
        XCTAssertEqual(element.confidence, 0.9)
        XCTAssertEqual(element.verbalDescription, "Čiarový kód / QR (notárska pripojka)")
        XCTAssertFalse(element.detectedByAI)
        XCTAssertEqual(element.reviewState, .pending)
        XCTAssertEqual(element.pageIndex, prepared.pageIndex)
    }

    func testContourSourceFindsDrawnStampRegion() throws {
        let image = try renderedContractPage()
        let candidates = try awaitAsyncThrowing {
            try await ContourCandidateSource().candidates(pageImage: image, pageIndex: 0)
        }
        // typicalContractPDF draws a ring at the lower right; expect a candidate whose
        // centre lies in that quadrant.
        XCTAssertTrue(candidates.contains { $0.box.midX > 0.5 && $0.box.midY < 0.5 },
                      "Kontúry nenašli kandidáta v pravom dolnom kvadrante: \(candidates.map(\.box))")
        XCTAssertTrue(candidates.allSatisfy { $0.sources == [.contour] })
    }

    func testSaliencySourceReturnsOnlyValidNormalizedBoxes() throws {
        let image = try renderedContractPage()
        let candidates = try awaitAsyncThrowing {
            try await SaliencyCandidateSource().candidates(pageImage: image, pageIndex: 0)
        }
        for c in candidates {
            XCTAssertTrue((0...1).contains(c.box.x) && (0...1).contains(c.box.y))
            XCTAssertLessThanOrEqual(c.box.x + c.box.width, 1.0001)
            XCTAssertLessThanOrEqual(c.box.y + c.box.height, 1.0001)
            XCTAssertGreaterThan(c.box.width, 0)
            XCTAssertGreaterThan(c.box.height, 0)
            XCTAssertEqual(c.sources, [.saliency])
        }
    }
}


final class AccurateTextExclusionsTests: XCTestCase {
    func testMergedAppendsNewBoxesAndSkipsDuplicates() {
        var fast = BuiltInVisionProvider.VisionExclusions()
        fast.textBoxes = [.init(x: 0.1, y: 0.1, width: 0.3, height: 0.05)]
        let duplicate = NormalizedRect(x: 0.1, y: 0.1, width: 0.3, height: 0.05)
        let fresh = NormalizedRect(x: 0.5, y: 0.5, width: 0.2, height: 0.05)
        let merged = AccurateTextExclusions.merged(into: fast, accurate: [duplicate, fresh])
        XCTAssertEqual(merged.textBoxes.count, 2)
        XCTAssertEqual(merged.textBoxes.last, fresh)
    }

    func testAccurateOCRFindsPrintedLinesOnTheContractFixture() async throws {
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        let page = try XCTUnwrap(document.page(at: 0))
        let image = try XCTUnwrap(BuiltInVisionProvider.render(page: page, targetWidth: 760)?.cgImage)
        let imageBox = TestUncheckedSendable(image)
        let boxes = await AccurateTextExclusions.textBoxes(in: imageBox.value)
        XCTAssertFalse(boxes.isEmpty, "Presné OCR má nájsť tlačený text fixtúry")
        XCTAssertTrue(boxes.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.x + $0.width <= 1.0001 && $0.y + $0.height <= 1.0001 })
    }
}

func awaitAsyncThrowing<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let expectation = XCTestExpectation(description: "async")
    nonisolated(unsafe) var result: Result<T, Error>?
    Task {
        do { result = .success(try await body()) } catch { result = .failure(error) }
        expectation.fulfill()
    }
    _ = XCTWaiter.wait(for: [expectation], timeout: 60)
    return try result!.get()
}
