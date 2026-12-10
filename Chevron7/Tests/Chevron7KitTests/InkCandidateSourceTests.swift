// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import CoreGraphics
@testable import Chevron7Kit

final class InkCandidateSourceTests: XCTestCase {
    /// White page of the detector's render width, drawn with a top-left origin.
    private func page(_ draw: (CGContext) -> Void) throws -> (pixels: PixelMap, image: CGImage) {
        let width = 760, height = 400
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.98, green: 0.98, blue: 0.97, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(context)
        let image = try XCTUnwrap(context.makeImage())
        return (try XCTUnwrap(PixelMap(cgImage: image, targetWidth: width)), image)
    }

    private func pixelRect(_ box: NormalizedRect, _ pixels: PixelMap) -> CGRect {
        PageCrop.pixelRect(for: box, imageWidth: pixels.width, imageHeight: pixels.height, margin: 0)
    }

    private func contains(_ candidates: [DetectionCandidate], _ expected: CGRect, in pixels: PixelMap,
                          tolerance: CGFloat = 4) -> Bool {
        candidates.contains {
            let r = pixelRect($0.box, pixels)
            return abs(r.minX - expected.minX) <= tolerance && abs(r.maxX - expected.maxX) <= tolerance &&
                abs(r.minY - expected.minY) <= tolerance && abs(r.maxY - expected.maxY) <= tolerance
        }
    }

    /// A red seal and a violet stamp ring that touch are proposed apart: the
    /// built-in detector grew one component over both (sample listina, 2026-12-09).
    func testRedSealAndVioletStampThatTouchAreProposedApart() throws {
        let seal = CGRect(x: 100, y: 100, width: 70, height: 70)
        let ring = CGRect(x: 165, y: 105, width: 80, height: 80)
        let (pixels, _) = try page { context in
            context.setFillColor(CGColor(red: 0.75, green: 0.12, blue: 0.1, alpha: 1))
            context.fillEllipse(in: seal)
            context.setStrokeColor(CGColor(red: 0.42, green: 0.3, blue: 0.75, alpha: 1))
            context.setLineWidth(3)
            context.strokeEllipse(in: ring.insetBy(dx: 1.5, dy: 1.5))
        }
        let candidates = InkCandidateSource().candidates(pixels: pixels, pageIndex: 0)
        XCTAssertTrue(candidates.allSatisfy { $0.sources == [.ink] })
        XCTAssertTrue(contains(candidates, seal, in: pixels), "\(candidates.map { pixelRect($0.box, pixels) })")
        XCTAssertTrue(contains(candidates, ring, in: pixels), "\(candidates.map { pixelRect($0.box, pixels) })")
    }

    /// The letters of a blue paraph ("J.K.") form one candidate.
    func testLettersOfAParaphFormOneCandidate() throws {
        let (pixels, _) = try page { context in
            context.setStrokeColor(CGColor(red: 0.15, green: 0.25, blue: 0.7, alpha: 1))
            context.setLineWidth(2)
            context.move(to: CGPoint(x: 40, y: 300)); context.addLine(to: CGPoint(x: 52, y: 330)); context.strokePath()
            context.move(to: CGPoint(x: 60, y: 300)); context.addLine(to: CGPoint(x: 70, y: 332)); context.strokePath()
            context.move(to: CGPoint(x: 70, y: 316)); context.addLine(to: CGPoint(x: 82, y: 300)); context.strokePath()
        }
        let candidates = InkCandidateSource().candidates(pixels: pixels, pageIndex: 0)
        XCTAssertTrue(contains(candidates, CGRect(x: 39, y: 299, width: 44, height: 34), in: pixels),
                      "\(candidates.map { pixelRect($0.box, pixels) })")
    }

    /// Black or grey printed text is never coloured ink.
    func testBlackTextProposesNothing() throws {
        let (pixels, _) = try page { context in
            context.setFillColor(CGColor(gray: 0.1, alpha: 1))
            for row in 0..<5 { context.fill(CGRect(x: 40, y: 40 + row * 20, width: 500, height: 8)) }
            context.setFillColor(CGColor(gray: 0.55, alpha: 1))
            context.fill(CGRect(x: 40, y: 200, width: 300, height: 8))
        }
        XCTAssertTrue(InkCandidateSource().candidates(pixels: pixels, pageIndex: 0).isEmpty)
    }

    /// One twist of a cord or a speck of colour is too small to take a model call.
    func testSpecksBelowTheSizeFloorAreDropped() throws {
        let (pixels, _) = try page { context in
            context.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1))
            context.fill(CGRect(x: 300, y: 200, width: 12, height: 20))
        }
        XCTAssertTrue(InkCandidateSource().candidates(pixels: pixels, pageIndex: 0).isEmpty)
    }

    /// A seal with a thin cord threaded beside it: the group and the dominant seal
    /// are both proposed, a few strokes of one signature are not split.
    func testDominantPartOfAGroupIsProposedOnItsOwn() throws {
        let seal = CGRect(x: 300, y: 100, width: 60, height: 60)
        let (pixels, _) = try page { context in
            context.setFillColor(CGColor(red: 0.75, green: 0.12, blue: 0.1, alpha: 1))
            context.fillEllipse(in: seal)
            context.fill(CGRect(x: 372, y: 60, width: 3, height: 140))
        }
        let candidates = InkCandidateSource().candidates(pixels: pixels, pageIndex: 0)
        XCTAssertTrue(contains(candidates, seal, in: pixels), "\(candidates.map { pixelRect($0.box, pixels) })")
        XCTAssertTrue(contains(candidates, CGRect(x: 300, y: 60, width: 75, height: 140), in: pixels))
    }

    func testHueFamilies() {
        XCTAssertEqual(InkCandidateSource.family(hue: 0), .red)
        XCTAssertEqual(InkCandidateSource.family(hue: 350), .red)
        XCTAssertEqual(InkCandidateSource.family(hue: 120), .green)
        XCTAssertEqual(InkCandidateSource.family(hue: 225), .blue)
        XCTAssertEqual(InkCandidateSource.family(hue: 250), .blue)
    }

    // MARK: - Gates

    private func exclusions(text: [NormalizedRect] = [], barcodes: [NormalizedRect] = []) -> BuiltInVisionProvider.VisionExclusions {
        var exclusions = BuiltInVisionProvider.VisionExclusions()
        exclusions.textBoxes = text
        exclusions.barcodeBoxes = barcodes
        return exclusions
    }

    /// OCR reads a pen stroke as words; coloured ink still reaches classification
    /// while a contour of the same box does not.
    func testInkCandidatePassesTheTextGateButNotABarcode() {
        let box = NormalizedRect(x: 0.7, y: 0.2, width: 0.15, height: 0.075)
        let text = exclusions(text: [box])
        XCTAssertTrue(CandidateMerger.passesGates(DetectionCandidate(pageIndex: 0, box: box, sources: [.ink]), exclusions: text))
        XCTAssertTrue(CandidateMerger.passesGates(DetectionCandidate(pageIndex: 0, box: box, sources: [.ink, .contour]), exclusions: text))
        XCTAssertFalse(CandidateMerger.passesGates(DetectionCandidate(pageIndex: 0, box: box, sources: [.contour]), exclusions: text))
        XCTAssertFalse(CandidateMerger.passesGates(DetectionCandidate(pageIndex: 0, box: box, sources: [.ink]),
                                                   exclusions: exclusions(barcodes: [box])))
    }

    func testInkCandidateSurvivesTheQualityFilterOverOCRText() throws {
        let (pixels, image) = try page { context in
            context.setStrokeColor(CGColor(red: 0.15, green: 0.25, blue: 0.7, alpha: 1))
            context.setLineWidth(2)
            context.move(to: CGPoint(x: 100, y: 100)); context.addCurve(to: CGPoint(x: 250, y: 110),
                control1: CGPoint(x: 150, y: 40), control2: CGPoint(x: 200, y: 160))
            context.strokePath()
        }
        let box = NormalizedRect(x: 0.1, y: 0.55, width: 0.25, height: 0.3)
        var text = exclusions(text: [box])
        text.textBoxes = [box]
        let prepared = PreparedPage(pageIndex: 0, pixels: pixels, image: image, exclusions: text)
        XCTAssertNotNil(CandidateQualityFilter.filter(DetectionCandidate(pageIndex: 0, box: box, sources: [.ink]), page: prepared))
        XCTAssertNil(CandidateQualityFilter.filter(DetectionCandidate(pageIndex: 0, box: box, sources: [.contour]), page: prepared))
    }

    /// Scanner shadows along the border came out as 4 px slivers and took 6 of the
    /// 12 model calls on the sample listina; a cord near the edge is far thicker.
    func testEdgeSliversAreDroppedButThickBoxesAtTheEdgeStay() {
        let none = exclusions()
        let sliver = DetectionCandidate(pageIndex: 0, box: .init(x: 0.001, y: 0.55, width: 0.004, height: 0.12), sources: [.contour])
        let rightSliver = DetectionCandidate(pageIndex: 0, box: .init(x: 0.994, y: 0.47, width: 0.005, height: 0.05), sources: [.contour])
        let cord = DetectionCandidate(pageIndex: 0, box: .init(x: 0.005, y: 0.77, width: 0.07, height: 0.2), sources: [.contour])
        let thinInside = DetectionCandidate(pageIndex: 0, box: .init(x: 0.5, y: 0.5, width: 0.004, height: 0.12), sources: [.contour])
        XCTAssertFalse(CandidateMerger.passesGates(sliver, exclusions: none))
        XCTAssertFalse(CandidateMerger.passesGates(rightSliver, exclusions: none))
        XCTAssertTrue(CandidateMerger.passesGates(cord, exclusions: none))
        XCTAssertTrue(CandidateMerger.passesGates(thinInside, exclusions: none))
    }

    // MARK: - Nested findings

    private func finding(_ kind: SecurityElement.Kind, _ box: NormalizedRect, ai: Bool = true) -> SecurityElement {
        SecurityElement(kind: kind, pageIndex: 0, boundingBox: box, confidence: 0.9, detectedByAI: ai, reviewState: .pending)
    }

    func testPiecesOfAFindingOfTheSameKindAreDropped() {
        let stamp = finding(.officialStamp, .init(x: 0.53, y: 0.2, width: 0.17, height: 0.12))
        let ringPiece = finding(.officialStamp, .init(x: 0.565, y: 0.30, width: 0.085, height: 0.014))
        let star = finding(.officialStamp, .init(x: 0.6, y: 0.25, width: 0.03, height: 0.02))
        let signature = finding(.handwrittenSignature, .init(x: 0.6, y: 0.22, width: 0.05, height: 0.03))
        let barcode = finding(.other, .init(x: 0.6, y: 0.25, width: 0.02, height: 0.02), ai: false)
        let kept = LayeredDetectionProvider.suppressingNested([ringPiece, stamp, star, signature, barcode])
        XCTAssertEqual(kept.map(\.id), [stamp.id, signature.id, barcode.id])
    }

    func testIdenticalFindingsKeepTheFirst() {
        let box = NormalizedRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1)
        let first = finding(.waxSeal, box), second = finding(.waxSeal, box)
        XCTAssertEqual(LayeredDetectionProvider.suppressingNested([first, second]).map(\.id), [first.id])
    }

    func testOverlappingFindingsOfDifferentKindsStay() {
        let seal = finding(.waxSeal, .init(x: 0.03, y: 0.84, width: 0.11, height: 0.07))
        let cord = finding(.bindingCord, .init(x: 0.02, y: 0.77, width: 0.07, height: 0.2))
        XCTAssertEqual(LayeredDetectionProvider.suppressingNested([seal, cord]).count, 2)
    }
    func testOfTwoBoxesOfOneElementTheTighterStays() {
        let loose = finding(.handwrittenSignature, .init(x: 0.70, y: 0.19, width: 0.20, height: 0.11))
        let tight = finding(.handwrittenSignature, .init(x: 0.71, y: 0.20, width: 0.16, height: 0.08))
        XCTAssertEqual(LayeredDetectionProvider.suppressingNested([loose, tight]).map(\.id), [tight.id])
    }

    /// Half a signature inside the whole one merges into it (2026-12-10: the
    /// contract's signatures were offered as pieces).
    func testALargePieceMergesIntoTheWholeElement() {
        let whole = finding(.handwrittenSignature, .init(x: 0.60, y: 0.30, width: 0.20, height: 0.06))
        var piece = finding(.handwrittenSignature, .init(x: 0.60, y: 0.30, width: 0.08, height: 0.065))
        piece.confidence = 0.95
        let kept = LayeredDetectionProvider.suppressingNested([piece, whole])
        XCTAssertEqual(kept.map(\.id), [whole.id])
        XCTAssertEqual(kept[0].boundingBox.height, 0.065, accuracy: 1e-9)
        XCTAssertEqual(kept[0].boundingBox.width, 0.20, accuracy: 1e-9)
        XCTAssertEqual(kept[0].confidence, 0.95, accuracy: 1e-9)
    }

    func testASignatureReadAsTwoWordsStaysWhole() {
        // The zápisnica's right signature: the whole box and both its words.
        let whole = finding(.handwrittenSignature, .init(x: 0.667, y: 0.279, width: 0.205, height: 0.038))
        let left = finding(.handwrittenSignature, .init(x: 0.667, y: 0.279, width: 0.096, height: 0.033))
        let right = finding(.handwrittenSignature, .init(x: 0.763, y: 0.287, width: 0.109, height: 0.030))
        XCTAssertEqual(LayeredDetectionProvider.suppressingNested([left, whole, right]).map(\.id), [whole.id])
    }

    func testABoxAroundSeveralElementsGivesWayToThem() {
        // The sample listina's top left: one box around the seal and the small stamp.
        let cluster = finding(.waxSeal, .init(x: 0.03, y: 0.772, width: 0.179, height: 0.204))
        let seal = finding(.waxSeal, .init(x: 0.037, y: 0.826, width: 0.101, height: 0.117))
        let stamp = finding(.officialStamp, .init(x: 0.101, y: 0.817, width: 0.104, height: 0.072))
        XCTAssertEqual(LayeredDetectionProvider.suppressingNested([cluster, seal, stamp]).map(\.id), [seal.id, stamp.id])
    }

    func testACordRunningUnderSealsStays() {
        let cord = finding(.bindingCord, .init(x: 0.016, y: 0.047, width: 0.112, height: 0.273))
        let seal = finding(.waxSeal, .init(x: 0.02, y: 0.09, width: 0.104, height: 0.069))
        let stamp = finding(.officialStamp, .init(x: 0.02, y: 0.2, width: 0.1, height: 0.07))
        XCTAssertEqual(LayeredDetectionProvider.suppressingNested([cord, seal, stamp]).count, 3)
    }


    /// A tricolour cord running under a red seal comes out as one tall box from its
    /// upper end to its lower one, hinted as a binding cord (sample listina: the
    /// cord was covered only in pieces beside the seal, best IoU 0.30).
    func testATricolourCordUnderASealIsOneTallBox() throws {
        let (pixels, _) = try page { context in
            // Twists one colour after another down the cord, as on the sample listina.
            for band in stride(from: 20, to: 380, by: 8) {
                let isRed = (band / 8) % 2 == 0
                context.setFillColor(isRed ? CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1)
                                           : CGColor(red: 0.15, green: 0.2, blue: 0.75, alpha: 1))
                context.fill(CGRect(x: 40, y: band, width: 16, height: 8))
            }
            context.setFillColor(CGColor(red: 0.75, green: 0.12, blue: 0.1, alpha: 1))
            context.fillEllipse(in: CGRect(x: 20, y: 170, width: 90, height: 50))
        }
        let candidates = InkCandidateSource().candidates(pixels: pixels, pageIndex: 0)
        let cords = candidates.filter { $0.kindHint == .bindingCord }.map { pixelRect($0.box, pixels) }
        XCTAssertEqual(cords.count, 1, "\(cords)")
        let cord = try XCTUnwrap(cords.first)
        XCTAssertLessThanOrEqual(cord.minY, 30); XCTAssertGreaterThanOrEqual(cord.maxY, 370)
        XCTAssertLessThanOrEqual(cord.minX, 40); XCTAssertGreaterThanOrEqual(cord.maxX, 56)
        XCTAssertLessThan(cord.width, 60, "the 90 px seal beside the cord stays out of its box")
    }

    /// A red seal and a violet stamp that touch are no cord, nor is one colour alone.
    func testASealBesideAStampIsNoCord() throws {
        let (pixels, _) = try page { context in
            context.setFillColor(CGColor(red: 0.75, green: 0.12, blue: 0.1, alpha: 1))
            context.fillEllipse(in: CGRect(x: 100, y: 100, width: 70, height: 70))
            context.setStrokeColor(CGColor(red: 0.42, green: 0.3, blue: 0.75, alpha: 1))
            context.setLineWidth(3)
            context.strokeEllipse(in: CGRect(x: 166, y: 106, width: 77, height: 77))
            context.setFillColor(CGColor(red: 0.15, green: 0.2, blue: 0.75, alpha: 1))
            context.fill(CGRect(x: 400, y: 20, width: 6, height: 360))
        }
        let candidates = InkCandidateSource().candidates(pixels: pixels, pageIndex: 0)
        XCTAssertTrue(candidates.allSatisfy { $0.kindHint != .bindingCord }, "\(candidates.map { pixelRect($0.box, pixels) })")
    }
}
