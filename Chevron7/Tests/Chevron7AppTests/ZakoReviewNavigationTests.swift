// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import PDFKit
import Chevron7Kit
@testable import Chevron7App

@MainActor
final class ZakoReviewNavigationTests: XCTestCase {
    func testEmptyConfirmationIsExplicitAndInvalidatedByANewFinding() throws {
        let store = try makeTwoPageStore()
        store.confirmNoSecurityElements()
        XCTAssertFalse(store.attestation.noSecurityElementsConfirmed)
        store.markPageReviewed(0)
        store.markPageReviewed(1)
        store.confirmNoSecurityElements()
        XCTAssertTrue(store.attestation.noSecurityElementsConfirmed)
        store.addPhysicalSecurityElement(kind: .bindingCord, pageIndex: 0,
            description: "Zväzok zviazaný šnúrkou", location: "Left edge", newDocumentPageIndex: 0)
        XCTAssertFalse(store.attestation.noSecurityElementsConfirmed)
        XCTAssertFalse(store.reviewedNonEmptyPages.contains(0))
        XCTAssertTrue(store.reviewedNonEmptyPages.contains(1))
        XCTAssertFalse(try XCTUnwrap(store.securityElements.last).hasScanRegion)
    }

    func testEditingConfirmedKindInvalidatesOnlyItsPage() throws {
        let store = try makeTwoPageStore()
        store.addSecurityElement(kind: .officialStamp, pageIndex: 0,
            rect: .init(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
        let id = try XCTUnwrap(store.securityElements.last?.id)
        store.confirmSecurityElement(id: id)
        store.markPageReviewed(0)
        store.markPageReviewed(1)
        store.updateElementKind(id: id, kind: .waxSeal)
        XCTAssertEqual(store.securityElements.first?.reviewState, .pending)
        XCTAssertFalse(store.reviewedNonEmptyPages.contains(0))
        XCTAssertTrue(store.reviewedNonEmptyPages.contains(1))
    }
    func testManualDetailStaysRequiredWhenElementMoves() throws {
        let store = try makeTwoPageStore()
        for kind in [SecurityElement.Kind.other, .permanentBinding] {
            store.addSecurityElement(kind: kind, pageIndex: 0,
                rect: .init(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
            let id = try XCTUnwrap(store.securityElements.last?.id)
            store.moveElement(id: id, center: .init(x: 0.5, y: 0.5))
            store.updateElementPage(id: id, pageIndex: 1)
            store.confirmSecurityElement(id: id)
            XCTAssertEqual(store.securityElements.last?.verbalDescription, "")
            XCTAssertTrue(AttestationValidator.validate(store.attestation,
                securityElements: store.confirmedSecurityElements, qualifiedTimestampTime: nil)
                .contains(.securityElementDescriptionRequired))
            store.updateElementDescription(id: id, text: "Spojené kovovým nitom")
            store.moveElement(id: id, center: .init(x: 0.4, y: 0.4))
            XCTAssertEqual(store.securityElements.last?.verbalDescription, "Spojené kovovým nitom")
        }
    }

    func testSheetCountsStayConsistentWithNonblankSizesAndManualEdits() throws {
        let store = try makeTwoPageStore()
        store.analysis.pageAnalyses[0].sizeClass = .a4Portrait
        store.analysis.pageAnalyses[1].sizeClass = .a3Portrait
        var blank = store.analysis.pageAnalyses[0]
        blank.pageIndex = 2
        blank.isEmpty = true
        store.analysis.pageAnalyses.append(blank)
        store.analysis.totalPages = 3
        store.prepareAttestationPrefill()

        func check(_ a3: Int, _ a4: Int) {
            XCTAssertEqual(store.effectiveSheetCount, a3 + a4)
            XCTAssertEqual(store.attestation.numberOfSheets, a3 + a4)
            XCTAssertEqual(store.attestation.sheetCountingMethod, store.sheetMethod)
            XCTAssertEqual(store.attestation.paperSizeBreakdown, [
                .init(sizeClass: .a3Portrait, sheets: a3), .init(sizeClass: .a4Portrait, sheets: a4)])
        }
        check(1, 1)
        store.sheetMethod = .oneSheetPerPage
        check(1, 1)
        store.sheetMethod = .manual
        check(1, 1)
        store.setManualSheetCount(2, for: .a4Portrait)
        check(1, 2)
        store.setManualSheetCount(0, for: .a4Portrait)
        store.setManualSheetCount(3, for: .unknown)
        store.applySheetMethodChange()
        check(1, 2)
        store.sheetMethod = .duplexEstimate
        check(1, 1)
        store.resetSession(keepingProfile: false)
        XCTAssertTrue(store.attestation.paperSizeBreakdown.isEmpty)
    }

    func testManualSheetsStartWithTheVisibleEstimate() throws {
        let store = try makeTwoPageStore()
        store.prepareAttestationPrefill()
        XCTAssertEqual(store.effectiveSheetCount, 1)
        store.sheetMethod = .oneSheetPerPage
        store.sheetMethod = .manual
        XCTAssertEqual(store.effectiveSheetCount, 2)
        let size = try XCTUnwrap(store.attestation.paperSizeBreakdown.first?.sizeClass)
        store.setManualSheetCount(4, for: size)
        XCTAssertEqual(store.effectiveSheetCount, 4)
        XCTAssertEqual(store.attestation.paperSizeBreakdown.first?.sheets, 4)
    }

    func testConfirmedPhysicalFindingOverridesBlankDetectionUntilRejected() throws {
        let store = try makeTwoPageStore()
        store.analysis.pageAnalyses[1].isEmpty = true
        store.analysis.nonEmptyPages = 1
        store.attestation.nonEmptyPageCount = 1
        let id = store.addPhysicalSecurityElement(kind: .watermark, pageIndex: 1,
            description: "Vodoznak viditeľný proti svetlu", location: "Mid", newDocumentPageIndex: 1)
        store.confirmSecurityElement(id: id)
        XCTAssertFalse(store.analysis.pageAnalyses[1].isEmpty)
        XCTAssertEqual(store.analysis.nonEmptyPages, 2)
        XCTAssertEqual(store.attestation.nonEmptyPageCount, 2)
        store.markPageReviewed(1)
        XCTAssertTrue(store.reviewedNonEmptyPages.contains(1))
        store.rejectSecurityElement(id: id)
        XCTAssertTrue(store.analysis.pageAnalyses[1].isEmpty)
        XCTAssertEqual(store.analysis.nonEmptyPages, 1)
        XCTAssertEqual(store.attestation.nonEmptyPageCount, 1)
    }

    func testMiddleEditsPreserveOrderAndPhysicalPageMappings() async throws {
        let store = try makeTwoPageStore()
        let a = SecurityElement(kind: .officialStamp, pageIndex: 0, boundingBox: .zero, confidence: 1)
        let b = SecurityElement(kind: .initial, pageIndex: 0, boundingBox: .zero, confidence: 1)
        let other = SecurityElement(kind: .initial, pageIndex: 1, boundingBox: .zero, confidence: 1)
        var physical = b
        physical.observation = .physicalOriginal
        physical.newDocumentPageIndex = 1

        store.securityElements = [a, b, other, a]
        store.reviewedNonEmptyPages = [0, 1]
        store.securityElements = [a, other, b, a]
        XCTAssertEqual(store.reviewedNonEmptyPages, [0, 1], "Order within each page did not change")
        store.securityElements = [a, other, a, b]
        XCTAssertEqual(store.reviewedNonEmptyPages, [1])

        store.reviewedNonEmptyPages = [0, 1]
        store.securityElements.insert(physical, at: 2)
        XCTAssertTrue(store.reviewedNonEmptyPages.isEmpty)
        store.reviewedNonEmptyPages = [0, 1]
        store.securityElements[2].newDocumentPageIndex = nil
        XCTAssertTrue(store.reviewedNonEmptyPages.isEmpty)
        store.reviewedNonEmptyPages = [0, 1]
        store.securityElements.remove(at: 2)
        XCTAssertEqual(store.reviewedNonEmptyPages, [1])
        await store.waitForBankWrites()
        XCTAssertNil(store.analysisWarning)
    }

    func testIdenticalCropOutsideEditedRangeKeepsItsBankEntryUntilLastRemoval() async throws {
        let store = try makeTwoPageStore()
        let crop = SecurityElement(kind: .officialStamp, pageIndex: 0, boundingBox: .zero, confidence: 1)
        let other = SecurityElement(kind: .initial, pageIndex: 1, boundingBox: .zero, confidence: 1)
        store.securityElements = [other, crop, other, crop]
        await store.waitForBankWrites()
        try await store.exampleBank.add(BankEntry(id: crop.id, label: .kind(crop.kind),
            documentSHA256: "synthetic", pageIndex: 0, box: crop.boundingBox,
            featureVector: FeatureVector(values: [1]), detectorVersion: "test"))
        store.securityElements.remove(at: 1)
        await store.waitForBankWrites()
        let retained = await store.exampleBank.entries()
        XCTAssertEqual(retained.map(\.id), [crop.id])
        store.securityElements.removeLast()
        await store.waitForBankWrites()
        let removed = await store.exampleBank.entries()
        XCTAssertTrue(removed.isEmpty)
    }

    private func makeTwoPageStore() throws -> ZakoSessionStore {
        let a4 = CGSize(width: 595, height: 842)
        let data = TestPDFBuilderApp.build(pages: [
            (a4, { ctx, size in TestPDFBuilderApp.text("Strana jeden", at: CGPoint(x: 60, y: size.height - 90), size: 16)(ctx, size) }),
            (a4, { ctx, size in TestPDFBuilderApp.text("Strana dva", at: CGPoint(x: 60, y: size.height - 90), size: 16)(ctx, size) })
        ])
        let settingsStore = makeSettingsStore()
        let original = settingsStore.settings
        addTeardownBlock { await MainActor.run { settingsStore.settings = original } }
        settingsStore.settings.learnFromReviews = false
        let bank = ExampleBank(directory: FileManager.default.temporaryDirectory.appendingPathComponent("nav-\(UUID().uuidString)", isDirectory: true))
        let store = ZakoSessionStore(settingsStore: settingsStore, exampleBank: bank)
        store.document = try XCTUnwrap(PDFDocument(data: data))
        store.documentData = data
        store.analysis = PDFAnalysisEngine().analyze(document: store.document!)
        XCTAssertEqual(store.analysis.nonEmptyPages, 2, "Fixtúra musí mať dve neprázdne strany")
        return store
    }

    func testMarkingAPageReviewedAdvancesToTheNextUnreviewedPage() throws {
        let store = try makeTwoPageStore()
        store.previewPageIndex = 0
        store.markPageReviewedAndAdvance(0)
        XCTAssertTrue(store.reviewedNonEmptyPages.contains(0))
        XCTAssertEqual(store.previewPageIndex, 1)

        store.markPageReviewedAndAdvance(1)
        XCTAssertEqual(store.previewPageIndex, 1, "Bez ďalšej neskontrolovanej strany zostane zobrazenie na mieste")
        XCTAssertTrue(store.unconfirmedNonEmptyPages.isEmpty)
    }

    func testConfirmAllPendingConfirmsOnlyThatPage() throws {
        let store = try makeTwoPageStore()
        let a = SecurityElement(kind: .officialStamp, pageIndex: 0, boundingBox: .init(x: 0.1, y: 0.1, width: 0.2, height: 0.2), confidence: 0.9)
        let b = SecurityElement(kind: .handwrittenSignature, pageIndex: 0, boundingBox: .init(x: 0.5, y: 0.1, width: 0.2, height: 0.1), confidence: 0.9)
        let other = SecurityElement(kind: .initial, pageIndex: 1, boundingBox: .init(x: 0.1, y: 0.1, width: 0.1, height: 0.1), confidence: 0.9)
        store.securityElements = [a, b, other]
        store.confirmAllPendingElements(onPage: 0)
        XCTAssertEqual(store.securityElements.filter { $0.pageIndex == 0 }.map(\.reviewState), [.confirmed, .confirmed])
        XCTAssertEqual(store.securityElements.first { $0.id == other.id }?.reviewState, .pending)
    }

    /// Nonsense suggestions go in one step: every finding still waiting is rejected, on one
    /// page or in the whole document, and one already confirmed stays as it is.
    func testRejectAllPendingOnAPageOrInTheWholeDocument() throws {
        let store = try makeTwoPageStore()
        let a = SecurityElement(kind: .officialStamp, pageIndex: 0, boundingBox: .init(x: 0.1, y: 0.1, width: 0.2, height: 0.2), confidence: 0.9)
        let b = SecurityElement(kind: .handwrittenSignature, pageIndex: 0, boundingBox: .init(x: 0.5, y: 0.1, width: 0.2, height: 0.1), confidence: 0.9)
        let kept = SecurityElement(kind: .initial, pageIndex: 1, boundingBox: .init(x: 0.1, y: 0.5, width: 0.1, height: 0.1), confidence: 0.9)
        let other = SecurityElement(kind: .initial, pageIndex: 1, boundingBox: .init(x: 0.1, y: 0.1, width: 0.1, height: 0.1), confidence: 0.9)
        store.securityElements = [a, b, kept, other]
        store.confirmSecurityElement(id: kept.id)

        XCTAssertEqual(store.rejectAllPendingElements(onPage: 0), 2)
        XCTAssertEqual(store.securityElements.filter { $0.pageIndex == 0 }.map(\.reviewState), [.rejected, .rejected])
        XCTAssertEqual(store.securityElements.first { $0.id == other.id }?.reviewState, .pending)

        XCTAssertEqual(store.rejectAllPendingElements(), 1)
        XCTAssertEqual(store.securityElements.first { $0.id == other.id }?.reviewState, .rejected)
        XCTAssertEqual(store.securityElements.first { $0.id == kept.id }?.reviewState, .confirmed)
        XCTAssertEqual(store.pendingElementCount(onPage: nil), 0)
    }
}
