// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import PDFKit
@testable import Chevron7Kit
@testable import Chevron7App

@MainActor
final class ZakoBankRecordingTests: XCTestCase {
    private struct ConstantPrints: FeaturePrintProviding {
        func featureVector(for image: CGImage) async throws -> FeatureVector { FeatureVector(values: [0.5]) }
    }

    private func makeStore(learn: Bool) throws -> (ZakoSessionStore, ExampleBank) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zako-bank-\(UUID().uuidString)", isDirectory: true)
        let bank = ExampleBank(directory: dir)
        let settingsStore = makeSettingsStore()
        // AppSettingsStore.settings.didSet persists to disk, so the user's real
        // settings must be put back when the test finishes.
        let originalSettings = settingsStore.settings
        addTeardownBlock {
            await MainActor.run { settingsStore.settings = originalSettings }
        }
        settingsStore.settings.learnFromReviews = learn
        let store = ZakoSessionStore(settingsStore: settingsStore, exampleBank: bank)
        store.bankRecorderFactory = { bank, version in
            ExampleBankRecorder(bank: bank, featurePrints: ConstantPrints(), detectorVersion: version)
        }
        let data = TestPDFBuilderApp.typicalContractPDF()
        store.document = try XCTUnwrap(PDFDocument(data: data))
        store.documentData = data
        store.analysis = PDFAnalysisEngine().analyze(document: store.document!)
        return (store, bank)
    }

    func testConfirmAndRejectWriteBankEntriesAndReturnRemovesThem() async throws {
        let (store, bank) = try makeStore(learn: true)
        let stamp = SecurityElement(kind: .officialStamp, pageIndex: 0,
                                    boundingBox: .init(x: 0.6, y: 0.1, width: 0.2, height: 0.2), confidence: 0.8)
        let noise = SecurityElement(kind: .handwrittenSignature, pageIndex: 0,
                                    boundingBox: .init(x: 0.1, y: 0.7, width: 0.3, height: 0.05), confidence: 0.5)
        store.securityElements = [stamp, noise]

        store.confirmSecurityElement(id: stamp.id)
        store.rejectSecurityElement(id: noise.id)
        await store.waitForBankWrites()

        let entries = await bank.entries()
        XCTAssertEqual(Set(entries.map(\.id)), [stamp.id, noise.id])
        XCTAssertEqual(entries.first { $0.id == stamp.id }?.label, .kind(.officialStamp))
        XCTAssertEqual(entries.first { $0.id == noise.id }?.label, .negative)

        store.returnSecurityElementToReview(id: stamp.id)
        await store.waitForBankWrites()
        let remainingIDs = await bank.entries().map(\.id)
        XCTAssertEqual(remainingIDs, [noise.id])
    }

    func testPhysicalObservationInvalidatesAndExcludesBothReferencedPages() async throws {
        let (store, bank) = try makeStore(learn: true)
        // Use two pages so the original and converted page references differ.
        store.document!.insert(try XCTUnwrap(store.document!.page(at: 0)?.copy() as? PDFPage), at: 1)
        store.documentData = try XCTUnwrap(store.document!.dataRepresentation())
        store.analysis = PDFAnalysisEngine().analyze(document: store.document!)
        store.markPageReviewed(0)
        store.markPageReviewed(1)
        await store.waitForBankWrites()
        let before = try await bank.reviewedPages()
        XCTAssertEqual(Set(before.map(\.pageIndex)), [0, 1])
        let id = store.addPhysicalSecurityElement(kind: .bindingCord, pageIndex: 0,
            description: "Trikolóra", location: "Left edge", newDocumentPageIndex: 1)
        store.confirmSecurityElement(id: id)
        store.markPageReviewed(0)
        store.markPageReviewed(1)
        await store.waitForBankWrites()
        let pages = try await bank.reviewedPages()
        let crops = await bank.entries()
        XCTAssertTrue(pages.isEmpty)
        XCTAssertTrue(crops.isEmpty)
    }

    func testQueuedPageInvalidationsFollowReplacedAndEditedDocumentBytes() async throws {
        let (store, bank) = try makeStore(learn: true)
        let directory = await bank.directory
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try XCTUnwrap(store.documentData)
        // Different trailing whitespace gives the same page distinct bank keys.
        let replacement = original + Data([0x0A])
        let edited = replacement + Data([0x20])
        let untouched = original + Data([0x20])
        for bytes in [original, replacement, edited, untouched] {
            store.documentData = bytes
            store.markPageReviewed(0)
        }
        await store.waitForBankWrites()
        let pages = try await bank.reviewedPages()
        XCTAssertEqual(pages.count, 4)

        // Replace the bytes before the previously enqueued invalidation runs.
        store.documentData = original
        store.unmarkPageReviewed(0)
        store.documentData = replacement
        store.unmarkPageReviewed(0)
        store.documentData?.append(0x20)
        store.unmarkPageReviewed(0)
        await store.waitForBankWrites()
        let remaining = try await ExampleBank(directory: directory).reviewedPages()
        XCTAssertEqual(remaining.map(\.documentSHA256), [AttestationClauseGenerator.sha256Hex(of: untouched)])

        // Recreate that review. Clearing the document must not invalidate the last key.
        store.markPageReviewed(0)
        store.documentData = nil
        store.unmarkPageReviewed(0)
        await store.waitForBankWrites()

        let reopened = ExampleBank(directory: directory)
        let saved = try await reopened.reviewedPages()
        XCTAssertEqual(Set(saved.map(\.documentSHA256)),
                       Set([edited, untouched].map { AttestationClauseGenerator.sha256Hex(of: $0) }))
        XCTAssertNil(store.analysisWarning)
    }

    func testLearningOffWritesNothing() async throws {
        let (store, bank) = try makeStore(learn: false)
        let stamp = SecurityElement(kind: .officialStamp, pageIndex: 0,
                                    boundingBox: .init(x: 0.6, y: 0.1, width: 0.2, height: 0.2), confidence: 0.8)
        store.securityElements = [stamp]
        store.confirmSecurityElement(id: stamp.id)
        await store.waitForBankWrites()
        let entries = await bank.entries()
        XCTAssertTrue(entries.isEmpty)
    }

    func testRapidDecisionsOnOneElementApplyInOrder() async throws {
        let (store, bank) = try makeStore(learn: true)
        let stamp = SecurityElement(kind: .officialStamp, pageIndex: 0,
                                    boundingBox: .init(x: 0.6, y: 0.1, width: 0.2, height: 0.2), confidence: 0.8)
        store.securityElements = [stamp]

        store.confirmSecurityElement(id: stamp.id)
        store.returnSecurityElementToReview(id: stamp.id)
        await store.waitForBankWrites()
        let entriesAfterReturn = await bank.entries()
        XCTAssertTrue(entriesAfterReturn.isEmpty, "Návrat na kontrolu po potvrdení musí záznam odstrániť")

        store.rejectSecurityElement(id: stamp.id)
        store.confirmSecurityElement(id: stamp.id)
        await store.waitForBankWrites()
        let entriesAfterConfirm = await bank.entries()
        XCTAssertEqual(entriesAfterConfirm.first?.label, .kind(.officialStamp))
    }

    private actor CropPrints: FeaturePrintProviding {
        private(set) var count = 0
        private var blocked = false
        private var hold: CheckedContinuation<Void, Never>?
        private var blockedIndex: URL?

        func block() { blocked = true }
        func release() {
            blocked = false
            hold?.resume()
            hold = nil
        }
        func blockFinalWrite(to url: URL) { blockedIndex = url }

        func featureVector(for image: CGImage) async throws -> FeatureVector {
            count += 1
            if blocked { await withCheckedContinuation { hold = $0 } }
            // Block the index write only after the previous crop has been removed.
            if let index = blockedIndex {
                blockedIndex = nil
                try FileManager.default.removeItem(at: index)
                try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
            }
            return FeatureVector(values: [0.5])
        }
    }

    private func cropStore() throws -> (ZakoSessionStore, ExampleBank, CropPrints) {
        let (store, bank) = try makeStore(learn: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: await bank.directory) }
        let prints = CropPrints()
        store.bankRecorderFactory = { bank, version in
            ExampleBankRecorder(bank: bank, featurePrints: prints, detectorVersion: version)
        }
        store.securityElements = [SecurityElement(kind: .officialStamp, pageIndex: 0,
            boundingBox: box(0.1), confidence: 0.8)]
        return (store, bank, prints)
    }

    private func box(_ x: Double) -> NormalizedRect {
        .init(x: x, y: 0.1, width: 0.2, height: 0.2)
    }

    func testOnlyQueuedCorrectionsAreReplacedAndTheReviewedPageIsInvalidated() async throws {
        let (store, bank, prints) = try cropStore()
        let id = store.securityElements[0].id
        store.confirmSecurityElement(id: id)
        for i in 1...30 { store.updateElementBoundingBox(id: id, boundingBox: box(0.1 + Double(i) / 100)) }
        store.updateElementBoundingBox(id: id, boundingBox: box(0.4)) // No-op keeps the queued crop.
        store.markPageReviewed(0)
        store.updateElementBoundingBox(id: id, boundingBox: box(0.5))
        await store.waitForBankWrites()

        let count = await prints.count
        XCTAssertEqual(count, 3, "The first confirmation and the corrections on either side of page review must run")
        let persisted = ExampleBank(directory: await bank.directory)
        let entries = await persisted.entries()
        let pages = try await persisted.reviewedPages()
        XCTAssertEqual(entries.map(\.id), [id])
        XCTAssertEqual(entries.map(\.box), [box(0.5)])
        XCTAssertTrue(pages.isEmpty)
        XCTAssertFalse(store.reviewedNonEmptyPages.contains(0))
        XCTAssertNil(store.analysisWarning)
    }

    func testCorrectionsDoNotCrossElementsDocumentsOrOtherDecisions() async throws {
        let (store, bank, prints) = try cropStore()
        let id = store.securityElements[0].id
        let other = SecurityElement(kind: .officialStamp, pageIndex: 0, boundingBox: box(0.7), confidence: 0.8)
        store.securityElements.append(other)
        store.confirmSecurityElement(id: id)
        store.confirmSecurityElement(id: other.id)
        store.updateElementBoundingBox(id: id, boundingBox: box(0.2))
        store.updateElementBoundingBox(id: other.id, boundingBox: box(0.6))
        store.updateElementBoundingBox(id: id, boundingBox: box(0.3))
        store.document = try XCTUnwrap(PDFDocument(data: XCTUnwrap(store.documentData)))
        store.updateElementBoundingBox(id: id, boundingBox: box(0.4))
        store.documentData?.append(10)
        store.updateElementBoundingBox(id: id, boundingBox: box(0.5))
        store.returnSecurityElementToReview(id: id)
        store.updateElementBoundingBox(id: id, boundingBox: box(0.55))
        store.rejectSecurityElement(id: id)
        store.updateElementBoundingBox(id: id, boundingBox: box(0.7))
        await store.waitForBankWrites()

        let count = await prints.count
        XCTAssertEqual(count, 8)
        let entries = await bank.entries()
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first { $0.id == id }?.label, .negative)
        XCTAssertEqual(entries.first { $0.id == id }?.box, box(0.55))
        XCTAssertEqual(entries.first { $0.id == other.id }?.box, box(0.6))
        XCTAssertNil(store.analysisWarning)
    }

    func testInFlightCorrectionAndExplicitWaitSurviveLaterChanges() async throws {
        let (store, bank, prints) = try cropStore()
        let id = store.securityElements[0].id
        store.confirmSecurityElement(id: id)
        await store.waitForBankWrites()
        await prints.block()
        store.updateElementBoundingBox(id: id, boundingBox: box(0.2))
        for _ in 0..<200 {
            if await prints.count == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let started = await prints.count
        XCTAssertEqual(started, 2)
        store.updateElementBoundingBox(id: id, boundingBox: box(0.3))
        let flush = Task.immediate { @MainActor in await store.waitForBankWrites() }
        store.updateElementBoundingBox(id: id, boundingBox: box(0.4))
        store.updateElementBoundingBox(id: id, boundingBox: box(0.5))
        await prints.release()
        await flush.value

        let count = await prints.count
        XCTAssertEqual(count, 4)
        let entries = await bank.entries()
        XCTAssertEqual(entries.map(\.box), [box(0.5)])
        XCTAssertNil(store.analysisWarning)
    }

    func testFailedFinalCorrectionWarnsAndLeavesNoStaleExample() async throws {
        let (store, bank, prints) = try cropStore()
        let id = store.securityElements[0].id
        store.confirmSecurityElement(id: id)
        store.markPageReviewed(0)
        await store.waitForBankWrites()
        let initial = await bank.entries()
        XCTAssertEqual(initial.map(\.id), [id])
        let index = await bank.indexURL
        await prints.blockFinalWrite(to: index)
        store.updateElementBoundingBox(id: id, boundingBox: box(0.2))
        store.updateElementBoundingBox(id: id, boundingBox: box(0.3))
        await store.waitForBankWrites()

        let persisted = ExampleBank(directory: await bank.directory)
        let entries = await persisted.entries()
        let pages = try await persisted.reviewedPages()
        let count = await prints.count
        XCTAssertEqual(count, 2)
        XCTAssertTrue(entries.isEmpty)
        XCTAssertTrue(pages.isEmpty)
        XCTAssertEqual(store.securityElements[0].reviewState, .confirmed)
        XCTAssertEqual(store.securityElements[0].boundingBox, box(0.3))
        XCTAssertNotNil(store.analysisWarning)

        // The bank has the attempted final crop in memory but no successful on-disk write.
        let attempted = await bank.entries()
        XCTAssertEqual(attempted.map(\.box), [box(0.3)])
        try FileManager.default.removeItem(at: index)
        store.updateElementBoundingBox(id: id, boundingBox: box(0.4))
        await store.waitForBankWrites()
        let recovered = ExampleBank(directory: await bank.directory)
        let saved = await recovered.entries()
        XCTAssertEqual(saved.map(\.box), [box(0.4)])
    }

    func testReviewedPagesAreLearnedInTheBackgroundOnlyWithLearningOn() async throws {
        for learn in [false, true] {
            let (store, bank) = try makeStore(learn: learn)
            let recorder = store.bankRecorderFactory(bank, "test")
            let document = UncheckedSendable(try XCTUnwrap(store.document)), data = try XCTUnwrap(store.documentData)
            try await recorder.recordReviewedPage(document: document.value, documentData: data, pageIndex: 0, elements: [])
            store.learnFromReviewedPages()
            await store.regionLearning?.value
            let state = await store.regionModels.state()
            XCTAssertEqual(state?.pages, learn ? 1 : nil)
            XCTAssertNotEqual(state?.isActive, true)
            let model = await store.regionModels.active()
            XCTAssertNil(model)
        }
    }

    func testLearningSheetSaysWhatTheTrialShowed() {
        let pages = (0..<10).map { index in
            ReviewedBankPage(documentSHA256: "doc\(index % 4)", pageIndex: index,
                             boxes: [.init(kind: .officialStamp, box: .init(x: 0.1, y: 0.1, width: 0.1, height: 0.1))],
                             reviewedAt: Date(timeIntervalSince1970: 0), detectorVersion: "test")
        }
        var state = RegionModelStore.State(trainedOn: "x", pages: 10, documents: 4, recall: 0.784, precision: 0.9, isActive: true)
        XCTAssertTrue(DetectorLearningSheet.regionText(nil, pages: []).hasPrefix("Keď skontrolujete 10 strán"))
        XCTAssertTrue(DetectorLearningSheet.regionText(nil, pages: pages).hasPrefix("Učenie z celých strán prebehne"))
        XCTAssertTrue(DetectorLearningSheet.regionText(state, pages: pages).contains("našla 78 % prvkov a 90 %"))
        state.isActive = false
        XCTAssertTrue(DetectorLearningSheet.regionText(state, pages: pages).contains("používa vstavané pravidlá"))
    }

    func testReviewStampCarriesDetectorIdentifier() throws {
        let (store, _) = try makeStore(learn: true)
        XCTAssertTrue(store.securityReviewStamp.detectorIdentifier.hasPrefix("LayeredDetectionProvider/"))
    }
}
