// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import ImageIO
import os
import XCTest
import PDFKit
@testable import Chevron7Kit

final class RegionModelTests: XCTestCase {
    /// Signatures near (1, 0, 0), stamps near (0, 1, 0), print near (0, 0, 1).
    private static func vector(_ kind: SecurityElement.Kind?, _ step: Int) -> [Float] {
        let noise = Float(step % 7) * 0.03
        switch kind {
        case .handwrittenSignature: return [1 - noise, noise, 0.1]
        case .officialStamp: return [noise, 1 - noise, 0]
        default: return [0.05, noise, 1 - noise]
        }
    }

    private static let samples: [RegionModel.Sample] = (0..<60).map { step in
        let kind: SecurityElement.Kind? = step % 6 == 0 ? .officialStamp : step % 6 == 1 ? .handwrittenSignature : nil
        return .init(vector: vector(kind, step), kind: kind)
    }

    func testTellsKindsAndBackgroundApart() throws {
        let model = try XCTUnwrap(RegionModel.train(on: Self.samples, trainedOn: "x"))
        for kind in [SecurityElement.Kind.handwrittenSignature, .officialStamp] {
            let best = try XCTUnwrap(model.bestKind(of: .init(values: Self.vector(kind, 3))))
            XCTAssertEqual(best.kind, kind)
            XCTAssertGreaterThan(best.probability, RegionModel.suggestionThreshold)
        }
        let print = try XCTUnwrap(model.bestKind(of: .init(values: Self.vector(nil, 3))))
        XCTAssertLessThan(print.probability, RegionModel.suggestionThreshold)
    }

    func testTheSamePagesGiveTheSameModelAndItSurvivesStorage() throws {
        let model = try XCTUnwrap(RegionModel.train(on: Self.samples, trainedOn: "x"))
        XCTAssertEqual(model, RegionModel.train(on: Self.samples, trainedOn: "x"))
        XCTAssertEqual(model, try PropertyListDecoder().decode(RegionModel.self, from: PropertyListEncoder().encode(model)))
    }

    func testNeedsBothElementsAndBackground() {
        XCTAssertNil(RegionModel.train(on: [], trainedOn: ""))
        XCTAssertNil(RegionModel.train(on: Self.samples.filter { $0.kind == nil }, trainedOn: ""))
        XCTAssertNil(RegionModel.train(on: Self.samples.filter { $0.kind != nil }, trainedOn: ""))
    }

    func testAnotherFeaturePrintLengthIsNotJudged() throws {
        let model = try XCTUnwrap(RegionModel.train(on: Self.samples, trainedOn: ""))
        XCTAssertNil(model.bestKind(of: .init(values: [1, 0])))
    }

    func testMinimiserFindsTheBottom() {
        let result = RegionModel.minimise([5, -3], iterations: 100) { p in
            ((p[0] - 1) * (p[0] - 1) + 10 * (p[1] - 2) * (p[1] - 2), [2 * (p[0] - 1), 20 * (p[1] - 2)])
        }
        XCTAssertEqual(result[0], 1, accuracy: 1e-3)
        XCTAssertEqual(result[1], 2, accuracy: 1e-3)
    }

    // MARK: - One box per element

    private func suggestion(_ x: Double, _ width: Double, _ kind: SecurityElement.Kind, _ confidence: Double) -> RegionSuggestion {
        .init(box: .init(x: x, y: 0.5, width: width, height: 0.1), kind: kind, confidence: confidence)
    }

    func testKeepsTheSurestBoxOfAnElementAndASignatureAcrossAStamp() {
        let kept = RegionSuggestion.oneBoxPerElement([
            suggestion(0.1, 0.2, .handwrittenSignature, 0.6), suggestion(0.12, 0.2, .handwrittenSignature, 0.9),
            suggestion(0.22, 0.2, .officialStamp, 0.7)])
        XCTAssertEqual(kept.map(\.confidence), [0.9, 0.7])
        XCTAssertEqual(kept.map(\.kind), [.handwrittenSignature, .officialStamp])
    }

    func testOneRegionHasOneKind() {
        XCTAssertEqual(RegionSuggestion.oneBoxPerElement([suggestion(0.1, 0.2, .officialStamp, 0.5), suggestion(0.1, 0.2, .waxSeal, 0.8)]).map(\.kind), [.waxSeal])
    }

    // MARK: - Learning from the bank

    private static func regions(document: String, spoiled: Bool = false) -> RegionModelStore.PageRegions {
        let boxes = (0..<6).map { NormalizedRect(x: 0.1, y: 0.05 + Double($0) * 0.15, width: 0.2, height: 0.1) }
        let kinds: [SecurityElement.Kind?] = [.handwrittenSignature, .officialStamp, nil, nil, nil, nil]
        let seed = document.utf8.reduce(0) { $0 + Int($1) }
        // Spoiled: what a region looks like says nothing about what it is.
        let vectors = kinds.enumerated().map { FeatureVector(values: vector(spoiled ? [nil, .officialStamp, .handwrittenSignature][(seed + $0.offset * 5) % 3] : $0.element, seed + $0.offset)) }
        return .init(document: document, proposed: boxes, proposedVectors: vectors,
                     reviewed: [.init(kind: .handwrittenSignature, box: boxes[0]), .init(kind: .officialStamp, box: boxes[1])],
                     reviewedVectors: [vectors[0], vectors[1]])
    }

    /// A bank of reviewed pages whose regions were already read, so nothing runs Vision.
    private func bank(pages count: Int, documents: Int, spoiled: Bool = false) throws -> ExampleBank {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let folder = directory.appendingPathComponent("regions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bank = ExampleBank(directory: directory)
        for index in 0..<count {
            let regions = Self.regions(document: "doc\(index % documents)", spoiled: spoiled)
            let page = ReviewedBankPage(documentSHA256: regions.document, pageIndex: index, boxes: regions.reviewed,
                                        reviewedAt: Date(timeIntervalSince1970: 1_000), detectorVersion: "test")
            try PropertyListEncoder().encode(regions).write(to: folder.appendingPathComponent(RegionModelStore.cacheName(for: page)))
            try awaitAsyncThrowing { try await bank.saveReviewedPage(page) }
        }
        return bank
    }

    /// The system service behind Vision stopped answering on 2026-12-30: the learning must
    /// end, keep what it read and finish the next time.
    func testAPageThatNeverAnswersEndsTheLearningAndTheNextOneFinishesIt() async throws {
        let bank = try bank(pages: 12, documents: 5)
        let folder = await bank.directory.appendingPathComponent("regions")
        let cached = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let missing = try XCTUnwrap(cached.sorted { $0.path < $1.path }.last)
        let saved = try PropertyListDecoder().decode(RegionModelStore.PageRegions.self, from: Data(contentsOf: missing))
        try FileManager.default.removeItem(at: missing)
        for page in try await bank.reviewedPages() {
            let url = await bank.pagesDirectory.appendingPathComponent(page.pageImageFileName)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.blankImage(at: url)
        }
        let answers = OSAllocatedUnfairLock(initialState: false)
        let store = RegionModelStore(bank: bank, pageTimeout: .milliseconds(500)) { _, _, _ in
            if !answers.withLock({ $0 }) { try? await Task.sleep(for: .seconds(30)) }
            return saved
        }
        do {
            try await store.refresh()
            XCTFail("a stalled page must end the learning")
        } catch is RegionModelStore.Stalled {}
        let none = await store.state()
        XCTAssertNil(none)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).count, 11)

        answers.withLock { $0 = true }
        let steps = OSAllocatedUnfairLock(initialState: [Int]())
        let state = try await store.refresh { done, _ in steps.withLock { $0.append(done) } }
        XCTAssertEqual(state?.isActive, true)
        XCTAssertEqual(steps.withLock { $0 }, Array(0...12))
    }

    private static func blankImage(at url: URL) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))
    }

    func testLearnsProvesItselfAndForgetsWithTheBank() throws {
        let bank = try bank(pages: 12, documents: 5)
        let store = RegionModelStore(bank: bank)
        let state = try XCTUnwrap(try awaitAsyncThrowing { try await store.refresh() })
        XCTAssertTrue(state.isActive)
        XCTAssertEqual(state.recall, 1)
        XCTAssertEqual(state.pages, 12)
        let model = try XCTUnwrap(awaitAsync { await store.active() })
        XCTAssertEqual(model.trainedOn, state.trainedOn)
        try awaitAsyncThrowing { try await bank.removeAll() }
        XCTAssertNil(awaitAsync { await store.active() })
        XCTAssertNil(try awaitAsyncThrowing { try await store.refresh() })
        XCTAssertNil(awaitAsync { await store.state() })
    }

    func testTooFewReviewsLeaveTheBuiltInDetection() throws {
        for (pages, documents) in [(9, 5), (12, 3)] {
            let store = RegionModelStore(bank: try bank(pages: pages, documents: documents))
            let state = try XCTUnwrap(try awaitAsyncThrowing { try await store.refresh() })
            XCTAssertFalse(state.isActive)
            XCTAssertNil(state.recall)
            XCTAssertNil(awaitAsync { await store.active() })
        }
    }

    func testAModelThatDoesNotProveItselfIsNotUsed() throws {
        let store = RegionModelStore(bank: try bank(pages: 15, documents: 5, spoiled: true))
        let state = try XCTUnwrap(try awaitAsyncThrowing { try await store.refresh() })
        XCTAssertNotNil(state.recall)
        XCTAssertFalse(state.isActive)
        XCTAssertNil(awaitAsync { await store.active() })
    }

    func testANewReviewReplacesTheOldRegions() throws {
        let bank = try bank(pages: 12, documents: 5)
        let store = RegionModelStore(bank: bank)
        let first = try XCTUnwrap(try awaitAsyncThrowing { try await store.refresh() })
        try awaitAsyncThrowing { try await bank.invalidateReviewedPage(documentSHA256: "doc0", pageIndex: 0) }
        let second = try XCTUnwrap(try awaitAsyncThrowing { try await store.refresh() })
        XCTAssertNotEqual(first.trainedOn, second.trainedOn)
        XCTAssertEqual(second.pages, 11)
        let folder = awaitAsync { await bank.directory }.appendingPathComponent("regions")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".regions") }.count, 11)
    }

    // MARK: - Detection

    private struct ConstantPrints: FeaturePrintProviding {
        let values: [Float]
        func featureVector(for image: CGImage) async throws -> FeatureVector { .init(values: values) }
    }

    private func detect(printing kind: SecurityElement.Kind?, examples: [(FeatureVector, BankLabel)] = []) throws -> [SecurityElement] {
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        let analyses = PDFAnalysisEngine().analyze(document: document).pageAnalyses.prefix(1)
        let classifier = FeaturePrintClassifier(examples: examples, featurePrints: ConstantPrints(values: Self.vector(kind, 3)))
        let provider = LayeredDetectionProvider(classifier: TwoStageClassifier(primary: classifier, secondary: nil), renderTargetWidth: 380)
            .withRegionModel(RegionModel.train(on: Self.samples, trainedOn: "0123456789abcdef"))
        XCTAssertTrue(provider.identifier.contains("regions(0123456789ab)"), provider.identifier)
        let doc = TestUncheckedSendable(document)
        return awaitAsync { await provider.detect(in: doc.value, pageAnalyses: Array(analyses)) }
    }

    func testTheLearnedModelDecidesEveryRegion() throws {
        let stamps = try detect(printing: .officialStamp)
        XCTAssertFalse(stamps.isEmpty)
        XCTAssertTrue(stamps.allSatisfy { $0.kind == .officialStamp && $0.reviewState == .pending && $0.detectedByAI })
        XCTAssertTrue(stamps.allSatisfy { $0.detectionSource?.hasSuffix("; regions") == true })
        XCTAssertTrue(try detect(printing: nil).isEmpty)
    }

    func testAnEarlierDecisionAboutTheSameCropComesFirst() throws {
        let same = FeatureVector(values: Self.vector(.officialStamp, 3))
        XCTAssertTrue(try detect(printing: .officialStamp, examples: [(same, .negative)]).isEmpty)
        let renamed = try detect(printing: .officialStamp, examples: [(same, .kind(.waxSeal))])
        XCTAssertFalse(renamed.isEmpty)
        XCTAssertTrue(renamed.allSatisfy { $0.kind == .waxSeal })
    }

    /// The app's provider reads the bank itself, so a stored rejection must reach this path.
    func testARejectionStoredInTheBankHoldsInTheAppsProvider() throws {
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        let analyses = Array(PDFAnalysisEngine().analyze(document: document).pageAnalyses.prefix(1))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let bank = ExampleBank(directory: directory), prints = ConstantPrints(values: Self.vector(.officialStamp, 3))
        let provider = LayeredDetectionProvider(classifier: TwoStageClassifier(primary: FeaturePrintClassifier(bank: bank, featurePrints: prints), secondary: nil), renderTargetWidth: 380)
            .withRegionModel(RegionModel.train(on: Self.samples, trainedOn: ""))
        let doc = TestUncheckedSendable(document)
        XCTAssertFalse(awaitAsync { await provider.detect(in: doc.value, pageAnalyses: analyses) }.isEmpty)
        let rejected = BankEntry(label: .negative, documentSHA256: "d", pageIndex: 0, box: .init(x: 0, y: 0, width: 0.1, height: 0.1),
                                 featureVector: .init(values: prints.values), detectorVersion: "test")
        try awaitAsyncThrowing { try await bank.add(rejected) }
        XCTAssertTrue(awaitAsync { await provider.detect(in: doc.value, pageAnalyses: analyses) }.isEmpty)
    }

    func testSimilarRejectionsDoNotHideAnElement() throws {
        let near = (0..<9).map { (FeatureVector(values: [Float($0) * 0.01, 0.7, 0.3]), BankLabel.negative) }
        XCTAssertFalse(try detect(printing: .officialStamp, examples: near).isEmpty)
    }
}
