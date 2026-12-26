// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics
import XCTest
@testable import Chevron7Kit

final class FeaturePrintClassifierTests: XCTestCase {
    private func v(_ a: Float, _ b: Float) -> FeatureVector { FeatureVector(values: [a, b]) }

    private actor CountingPrints: FeaturePrintProviding {
        private(set) var count = 0

        func featureVector(for image: CGImage) async throws -> FeatureVector {
            count += 1
            return FeatureVector(values: [1, 0])
        }
    }

    private struct Secondary: ElementClassifying {
        func classify(crop: CGImage, hint: SecurityElement.Kind?) async throws -> ElementJudgement {
            ElementJudgement(kind: .initial, confidence: 0.9, decidedBy: .foundationModel)
        }
    }

    func testEmptySnapshotSkipsFeatureExtractionAndKeepsFallbacks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bank = ExampleBank(directory: directory)
        let prints = CountingPrints()
        let live = FeaturePrintClassifier(bank: bank, featurePrints: prints)
        let empty = await live.snapshot()
        let context = try XCTUnwrap(CGContext(data: nil, width: 12, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let crop = try XCTUnwrap(context.makeImage())
        let query = v(1, 0)
        try await bank.add(BankEntry(label: .negative, documentSHA256: "fixture", pageIndex: 0,
                                     box: .init(x: 0, y: 0, width: 1, height: 1),
                                     featureVector: query, detectorVersion: "test"))

        // A later review does not change the snapshot used by an in-progress detection run.
        let result = try await empty.classify(crop: crop, hint: .officialStamp)
        XCTAssertEqual(result, .unsure)
        let hints = TwoStageClassifier(primary: empty, secondary: nil)
        let fallback = await hints.classify(crop: crop, hint: .officialStamp, hintConfidence: 0.7)
        XCTAssertEqual(fallback, ElementJudgement(kind: .officialStamp, confidence: 0.7, decidedBy: .builtInHint))
        let model = TwoStageClassifier(primary: empty, secondary: Secondary())
        let answer = await model.classify(crop: crop, hint: .officialStamp, hintConfidence: 0.7)
        XCTAssertEqual(answer, ElementJudgement(kind: .initial, confidence: 0.9, decidedBy: .foundationModel))
        let skipped = await prints.count
        XCTAssertEqual(skipped, 0)

        let current = try await live.classify(crop: crop, hint: .officialStamp)
        let fresh = try await live.snapshot().classify(crop: crop, hint: .officialStamp)
        XCTAssertTrue(current.isExactMatch)
        XCTAssertNil(current.kind)
        XCTAssertEqual(current, fresh)
        let extracted = await prints.count
        XCTAssertEqual(extracted, 2)
    }

    func testDistanceIsEuclidean() {
        XCTAssertEqual(v(0, 0).distance(to: v(3, 4)), 5, accuracy: 1e-9)
    }

    func testVoteReturnsNearestLabelWithMargin() {
        let examples: [(FeatureVector, BankLabel)] = [
            (v(1, 0), .kind(.officialStamp)), (v(1.1, 0), .kind(.officialStamp)), (v(0.9, 0), .kind(.officialStamp)),
            (v(0, 1), .kind(.handwrittenSignature)), (v(0, 1.1), .negative)
        ]
        let judgement = FeaturePrintClassifier.vote(query: v(1, 0.05), examples: examples, k: 5)
        XCTAssertEqual(judgement.kind, .officialStamp)
        XCTAssertEqual(judgement.decidedBy, .featurePrintKNN)
        XCTAssertGreaterThan(judgement.margin, 0.25)
        XCTAssertEqual(judgement.supportCount, 3)
    }

    func testNegativeWinnerYieldsNilKind() {
        let examples: [(FeatureVector, BankLabel)] = [(v(0, 0), .negative), (v(0.1, 0), .negative), (v(5, 5), .kind(.initial))]
        // Off both negatives, so the vote runs instead of the exact-match rule.
        let judgement = FeaturePrintClassifier.vote(query: v(0.05, 0.05), examples: examples, k: 3)
        XCTAssertFalse(judgement.isExactMatch)
        XCTAssertNil(judgement.kind)
        XCTAssertEqual(judgement.supportCount, 2)
    }

    func testEmptyBankYieldsZeroConfidence() {
        let judgement = FeaturePrintClassifier.vote(query: v(0, 0), examples: [], k: 5)
        XCTAssertNil(judgement.kind)
        XCTAssertEqual(judgement.confidence, 0)
        XCTAssertEqual(judgement.margin, 0)
        XCTAssertEqual(judgement.supportCount, 0)
    }

    /// One earlier decision on the very same crop outweighs any number of merely
    /// similar examples: the reviewer already ruled on exactly this region.
    func testExactMatchIsDecisiveWithASingleExample() {
        let examples: [(FeatureVector, BankLabel)] = [
            (v(0, 0), .negative),
            (v(0.5, 0), .kind(.initial)), (v(0.5, 0.1), .kind(.initial)),
            (v(0.5, 0.2), .kind(.initial)), (v(0.5, 0.3), .kind(.initial))
        ]
        let judgement = FeaturePrintClassifier.vote(query: v(0, 0.01), examples: examples, k: 5)
        XCTAssertTrue(judgement.isExactMatch)
        XCTAssertNil(judgement.kind)
        XCTAssertEqual(judgement.supportCount, 1)
        XCTAssertEqual(judgement.confidence, 1)
    }

    func testConflictingExactMatchesAreNotDecisive() {
        let examples: [(FeatureVector, BankLabel)] = [(v(0, 0), .negative), (v(0.01, 0), .kind(.initial))]
        let judgement = FeaturePrintClassifier.vote(query: v(0, 0), examples: examples, k: 5)
        XCTAssertFalse(judgement.isExactMatch)
    }

    func testSimilarButDistinctCropIsNotAnExactMatch() {
        let examples: [(FeatureVector, BankLabel)] = [(v(0, 0), .negative)]
        let judgement = FeaturePrintClassifier.vote(query: v(Float(FeaturePrintClassifier.exactMatchDistance * 2), 0),
                                                    examples: examples, k: 5)
        XCTAssertFalse(judgement.isExactMatch)
    }
}
