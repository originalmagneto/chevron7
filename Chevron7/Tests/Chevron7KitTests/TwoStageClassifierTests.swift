// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import CoreGraphics
@testable import Chevron7Kit

final class TwoStageClassifierTests: XCTestCase {
    private func knn(_ kind: SecurityElement.Kind?, conf: Double, margin: Double, support: Int) -> ElementJudgement {
        ElementJudgement(kind: kind, confidence: conf, margin: margin, decidedBy: .featurePrintKNN, supportCount: support)
    }
    private func fm(_ kind: SecurityElement.Kind?, conf: Double, desc: String = "",
                    isUnsure: Bool = false) -> ElementJudgement {
        ElementJudgement(kind: kind, confidence: conf, descriptionSK: desc, decidedBy: .foundationModel,
                         isUnsure: isUnsure)
    }

    func testConfidentKNNWins() {
        let result = TwoStageClassifier.decide(primary: knn(.officialStamp, conf: 0.8, margin: 0.6, support: 5),
                                               secondary: fm(.handwrittenSignature, conf: 0.9),
                                               hint: nil, hintConfidence: nil, minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertEqual(result?.kind, .officialStamp)
        XCTAssertEqual(result?.decidedBy, .featurePrintKNN)
    }

    func testWeakKNNDefersToFoundationModelAndBlendsWhenAgreeing() {
        let result = TwoStageClassifier.decide(primary: knn(.officialStamp, conf: 0.5, margin: 0.1, support: 4),
                                               secondary: fm(.officialStamp, conf: 0.9, desc: "Pečiatka."),
                                               hint: nil, hintConfidence: nil, minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertEqual(result?.kind, .officialStamp)
        XCTAssertEqual(result?.decidedBy, .foundationModel)
        XCTAssertEqual(result!.confidence, 0.6 * 0.9 + 0.4 * 0.5, accuracy: 1e-9)
        XCTAssertEqual(result?.descriptionSK, "Pečiatka.")
    }

    func testLowSupportDefersEvenWithHighMargin() {
        let result = TwoStageClassifier.decide(primary: knn(.initial, conf: 1, margin: 1, support: 1),
                                               secondary: fm(.handwrittenSignature, conf: 0.7),
                                               hint: nil, hintConfidence: nil, minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertEqual(result?.kind, .handwrittenSignature)
        XCTAssertEqual(result!.confidence, 0.7, accuracy: 1e-9)
    }

    func testExactMatchNegativeIsDecisiveDespiteLowSupport() {
        var exact = knn(nil, conf: 1, margin: 1, support: 1)
        exact.isExactMatch = true
        XCTAssertTrue(TwoStageClassifier.isConfident(exact, minimumSupport: 3, minimumMargin: 0.25))
        let result = TwoStageClassifier.decide(primary: exact, secondary: fm(.initial, conf: 0.9),
                                               hint: .initial, hintConfidence: 0.7, minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertNil(result)
    }

    func testExactMatchPositiveIsDecisiveDespiteLowSupport() {
        var exact = knn(.waxSeal, conf: 1, margin: 1, support: 1)
        exact.isExactMatch = true
        let result = TwoStageClassifier.decide(primary: exact, secondary: fm(.initial, conf: 0.9),
                                               hint: nil, hintConfidence: nil, minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertEqual(result?.kind, .waxSeal)
        XCTAssertEqual(result?.decidedBy, .featurePrintKNN)
    }

    func testFoundationModelNegativeDiscardsCandidate() {
        let result = TwoStageClassifier.decide(primary: knn(nil, conf: 0, margin: 0, support: 0),
                                               secondary: fm(nil, conf: 0.9),
                                               hint: .officialStamp, hintConfidence: 0.7, minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertNil(result)
    }

    func testNoSecondaryFallsBackToHint() {
        let result = TwoStageClassifier.decide(primary: knn(nil, conf: 0, margin: 0, support: 0),
                                               secondary: nil,
                                               hint: .handwrittenSignature, hintConfidence: 0.66, minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertEqual(result?.kind, .handwrittenSignature)
        XCTAssertEqual(result!.confidence, 0.66, accuracy: 1e-9)
        XCTAssertEqual(result?.decidedBy, .builtInHint)
    }

    func testNoSecondaryAndNoHintDiscards() {
        let result = TwoStageClassifier.decide(primary: knn(nil, conf: 0, margin: 0, support: 0),
                                               secondary: nil, hint: nil, hintConfidence: nil,
                                               minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertNil(result)
    }

    /// A negative vote that is not an exact match does not generalize, so it never
    /// vetoes a hinted candidate (2026-12-09: distant text-block rejections hid
    /// every element of a fresh scan).
    func testNonExactKNNNegativeFallsBackToHint() {
        let result = TwoStageClassifier.decide(primary: knn(nil, conf: 0.9, margin: 0.8, support: 6),
                                               secondary: nil, hint: .officialStamp, hintConfidence: 0.9,
                                               minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertEqual(result?.kind, .officialStamp)
        XCTAssertEqual(result?.decidedBy, .builtInHint)
    }

    func testNonExactKNNNegativeDefersToFoundationModel() {
        let result = TwoStageClassifier.decide(primary: knn(nil, conf: 0.9, margin: 0.8, support: 6),
                                               secondary: fm(.bindingCord, conf: 0.8),
                                               hint: nil, hintConfidence: nil,
                                               minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertEqual(result?.kind, .bindingCord)
        XCTAssertEqual(result?.decidedBy, .foundationModel)
    }

    func testNonExactKNNNegativeIsNotConfident() {
        XCTAssertFalse(TwoStageClassifier.isConfident(knn(nil, conf: 0.9, margin: 0.8, support: 6),
                                                      minimumSupport: 3, minimumMargin: 0.25))
    }

    private struct FixedFeaturePrint: FeaturePrintProviding {
        let vector: FeatureVector
        func featureVector(for image: CGImage) async throws -> FeatureVector { vector }
    }

    /// Regression with a real kNN vote: a bank of only distant negatives (as the
    /// owner's text-block rejections, beyond `negativeVetoDistance`) must not
    /// suppress a hinted candidate, while an exact rejection of the same crop still does.
    func testBankOfDistantNegativesDoesNotSuppressHintedCandidate() throws {
        let image = try blankImage()
        let query = FeatureVector(values: [0, 0])
        let distant: [(FeatureVector, BankLabel)] = [
            (FeatureVector(values: [0.4, 0]), .negative), (FeatureVector(values: [0, 0.45]), .negative),
            (FeatureVector(values: [0.4, 0.2]), .negative), (FeatureVector(values: [0.35, 0.3]), .negative),
            (FeatureVector(values: [0.5, 0.2]), .negative)
        ]
        let knnOnly = FeaturePrintClassifier(examples: distant, featurePrints: FixedFeaturePrint(vector: query))
        let vote = awaitAsync { try? await knnOnly.classify(crop: image, hint: nil) }
        XCTAssertNil(vote?.kind)
        XCTAssertEqual(vote?.isExactMatch, false)
        XCTAssertGreaterThanOrEqual(vote?.supportCount ?? 0, 3)

        let classifier = TwoStageClassifier(primary: knnOnly, secondary: nil)
        let result = awaitAsync { await classifier.classify(crop: image, hint: .handwrittenSignature,
                                                            hintConfidence: 0.75) }
        XCTAssertEqual(result?.kind, .handwrittenSignature)
        XCTAssertEqual(result?.decidedBy, .builtInHint)

        let exact = FeaturePrintClassifier(examples: distant + [(query, .negative)],
                                           featurePrints: FixedFeaturePrint(vector: query))
        let rejected = TwoStageClassifier(primary: exact, secondary: nil)
        let none = awaitAsync { await rejected.classify(crop: image, hint: .handwrittenSignature,
                                                        hintConfidence: 0.75) }
        XCTAssertNil(none)
    }

    private func knn(_ kind: SecurityElement.Kind?, support: Int, nearest: Double) -> ElementJudgement {
        ElementJudgement(kind: kind, confidence: 0.9, margin: 0.8, decidedBy: .featurePrintKNN,
                         supportCount: support, nearestDistance: nearest)
    }

    /// A rejection this close to another document's crop is the same thing again
    /// (2026-12-10: the bank's logo, rejected on every page of the other copy,
    /// came back as a binding cord on page 4).
    func testCloseKNNNegativeVetoesHintAndModel() {
        let close = knn(nil, support: 5, nearest: 0.30)
        XCTAssertTrue(TwoStageClassifier.isConfident(close, minimumSupport: 3, minimumMargin: 0.25))
        XCTAssertNil(TwoStageClassifier.decide(primary: close, secondary: fm(.bindingCord, conf: 1),
                                               hint: .handwrittenSignature, hintConfidence: 0.92,
                                               minimumSupport: 3, minimumMargin: 0.25))
        XCTAssertFalse(TwoStageClassifier.isConfident(knn(nil, support: 5, nearest: 0.40),
                                                      minimumSupport: 3, minimumMargin: 0.25))
    }

    /// A positive vote whose nearest example is far away no longer decides alone
    /// (2026-12-10: pieces of signatures at 0.54 to 0.96 were marked as signatures).
    func testDistantKNNPositiveDefersToModel() {
        let distant = knn(.handwrittenSignature, support: 3, nearest: 0.7)
        XCTAssertFalse(TwoStageClassifier.isConfident(distant, minimumSupport: 3, minimumMargin: 0.25))
        XCTAssertTrue(TwoStageClassifier.isConfident(knn(.handwrittenSignature, support: 3, nearest: 0.45),
                                                     minimumSupport: 3, minimumMargin: 0.25))
        XCTAssertNil(TwoStageClassifier.decide(primary: distant, secondary: fm(nil, conf: 0.8),
                                               hint: nil, hintConfidence: nil,
                                               minimumSupport: 3, minimumMargin: 0.25))
    }

    /// When the model gives no answer and no hint exists, a well supported positive
    /// vote stays as a suggestion instead of vanishing.
    func testUnsureModelKeepsSupportedKNNSuggestion() {
        let distant = knn(.handwrittenSignature, support: 3, nearest: 0.7)
        let result = TwoStageClassifier.decide(primary: distant, secondary: fm(nil, conf: 0, isUnsure: true),
                                               hint: nil, hintConfidence: nil,
                                               minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertEqual(result?.kind, .handwrittenSignature)
        XCTAssertEqual(result?.decidedBy, .featurePrintKNN)
        XCTAssertNil(TwoStageClassifier.decide(primary: knn(.handwrittenSignature, support: 2, nearest: 0.7),
                                               secondary: fm(nil, conf: 0, isUnsure: true),
                                               hint: nil, hintConfidence: nil,
                                               minimumSupport: 3, minimumMargin: 0.25))
    }

    func testUnsureSecondaryFallsThroughToHint() {
        let result = TwoStageClassifier.decide(primary: knn(nil, conf: 0, margin: 0, support: 0),
                                               secondary: fm(nil, conf: 0, isUnsure: true),
                                               hint: .officialStamp, hintConfidence: 0.7,
                                               minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertEqual(result?.kind, .officialStamp)
        XCTAssertEqual(result?.decidedBy, .builtInHint)
    }

    func testUnsureSecondaryWithoutHintDiscards() {
        let result = TwoStageClassifier.decide(primary: knn(nil, conf: 0, margin: 0, support: 0),
                                               secondary: fm(nil, conf: 0, isUnsure: true),
                                               hint: nil, hintConfidence: nil,
                                               minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertNil(result)
    }

    /// A model answer of "not a security element" is decisive even at confidence 0,
    /// so it must beat the built-in hint instead of falling through to it.
    func testDecisiveNegativeSecondaryDiscardsHintedCandidateEvenAtZeroConfidence() {
        let result = TwoStageClassifier.decide(primary: knn(nil, conf: 0, margin: 0, support: 0),
                                               secondary: fm(nil, conf: 0, isUnsure: false),
                                               hint: .handwrittenSignature, hintConfidence: 0.75,
                                               minimumSupport: 3, minimumMargin: 0.25)
        XCTAssertNil(result)
    }

    private final class CountingClassifier: ElementClassifying, @unchecked Sendable {
        let judgement: ElementJudgement
        var calls = 0
        init(_ judgement: ElementJudgement) { self.judgement = judgement }
        func classify(crop: CGImage, hint: SecurityElement.Kind?) async throws -> ElementJudgement {
            calls += 1
            return judgement
        }
    }

    private func blankImage() throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(ctx.makeImage())
    }

    func testSecondaryIsConsultedOnlyWhenPrimaryIsUnsure() throws {
        let image = try blankImage()
        let confident = CountingClassifier(knn(.officialStamp, conf: 0.9, margin: 0.9, support: 9))
        let weak = CountingClassifier(knn(.officialStamp, conf: 0.4, margin: 0.05, support: 9))
        let secondary = CountingClassifier(fm(.officialStamp, conf: 0.8))

        let a = TwoStageClassifier(primary: confident, secondary: secondary)
        _ = awaitAsync { await a.classify(crop: image, hint: nil, hintConfidence: nil) }
        XCTAssertEqual(secondary.calls, 0)

        let b = TwoStageClassifier(primary: weak, secondary: secondary)
        let result = awaitAsync { await b.classify(crop: image, hint: nil, hintConfidence: nil) }
        XCTAssertEqual(secondary.calls, 1)
        XCTAssertEqual(result?.decidedBy, .foundationModel)
    }
}
