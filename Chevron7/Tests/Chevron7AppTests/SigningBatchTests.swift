// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CryptoKit
import Foundation
import UniformTypeIdentifiers
import AppKit
import PDFKit
import XCTest
import Chevron7TestSupport
import Chevron7Kit
@testable import Chevron7App

@MainActor
final class SigningBatchTests: XCTestCase {
    func testBatchCountsTrackStateChangesWithoutCountingInFlightItemsAsDone() {
        let store = makeStore(provider: RecordingSigningProvider())
        typealias Counts = SigningSessionStore.BatchCounts
        XCTAssertEqual(store.batchCounts, Counts())
        let states: [SigningSessionStore.BatchItemState] = [
            .pending, .pending, .signing, .signed, .signed, .failed, .skipped, .cancelled,
        ]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("batch.pdf")
        store.batchItems = states.map {
            .init(id: UUID(), displayName: "batch.pdf", url: url, state: $0)
        }
        let initial = store.batchCounts
        XCTAssertEqual(initial, Counts(pending: 2, signed: 2, failed: 1, skipped: 1, cancelled: 1))
        XCTAssertEqual(initial.retryable, 1)
        store.batchItems[5].signatureUnconfirmed = true
        let unknown = store.batchCounts
        XCTAssertEqual(unknown.failed, 1)
        XCTAssertEqual(unknown.unconfirmed, 1)
        XCTAssertEqual(unknown.retryable, 0)
        store.batchItems[5].signatureUnconfirmed = false
        store.batchItems[2].state = .signed
        store.batchItems[5].state = .pending
        XCTAssertEqual(store.batchCounts, Counts(pending: 3, signed: 3, skipped: 1, cancelled: 1))
        XCTAssertEqual(initial.signed, 2)
        store.batchItems.removeAll()
        XCTAssertEqual(store.batchCounts, Counts())
    }

    func testLoadingADropHoldsTheSelectionAcrossCommands() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let urls = [makePDF(named: "first.pdf"), makePDF(named: "second.pdf")]
        await store.addDocuments(at: urls)
        let first = try XCTUnwrap(store.queue.first?.id)
        store.isLoadingDrop = true
        XCTAssertFalse(store.canOpenDocuments)
        XCTAssertFalse(store.canSign)
        XCTAssertFalse(store.canSignViaMobile)
        await store.selectQueueItem(first)
        await store.openDocuments([urls[0]])
        await store.sign()
        XCTAssertEqual(store.sourceURL, urls[1])
        let requests = await provider.recordedRequests()
        XCTAssertTrue(requests.isEmpty)
        store.isLoadingDrop = false
        await store.openDocuments([urls[0]])
        XCTAssertEqual(store.sourceURL, urls[0])
    }

    func testUnreadableSelectionCannotSignThePreviousPreview() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        await store.loadDocument(at: first)
        XCTAssertNotNil(store.document)
        let broken = first.deletingLastPathComponent().appendingPathComponent("broken.pdf")
        try Data("invalid".utf8).write(to: broken)

        await store.loadDocument(at: broken)
        XCTAssertNotNil(store.lastError)
        XCTAssertNil(store.document)
        XCTAssertNil(store.sourceURL)
        XCTAssertNil(store.selectedQueueID)
        XCTAssertFalse(store.canSign)
        XCTAssertFalse(store.canSignViaMobile)
        await store.sign()
        let requests = await provider.recordedRequests()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(store.queue.first?.status, .ready)
        await store.loadDocument(at: first)
        XCTAssertEqual(store.sourceURL, first)
        XCTAssertNil(store.lastError)
    }

    func testSCEOpensAndSignsTheOriginalContainer() async throws {
        let provider = RecordingSigningProvider(addsSignatureToExistingContainer: true)
        let store = makeStore(provider: provider)
        let file = try makeContainer(named: "zmluva.SCE")
        await store.loadDocument(at: file)
        XCTAssertEqual(store.sourceSignatureKind, .asicContainer)
        XCTAssertNotNil(store.document)
        await store.sign()
        let requests = await provider.recordedRequests()
        XCTAssertEqual(requests.first?.filename, file.lastPathComponent)
        XCTAssertEqual(requests.first?.pdfData, try Data(contentsOf: file))
    }

    func testReplacingAnOpenPDFRequiresReviewBeforeSigning() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let url = makePDF(named: "first.pdf")
        await store.loadDocument(at: url)
        let replacement = try Data(contentsOf: makePDF(named: "other.pdf", pageCount: 2))
        try replacement.write(to: url, options: .atomic)
        await store.sign()
        let requests = await provider.recordedRequests()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertNotNil(store.lastError)
        await store.loadDocument(at: url)
        XCTAssertEqual(store.document?.pageCount, 2)
        await store.sign()
        let retried = await provider.recordedRequests()
        XCTAssertEqual(retried.count, 1)
        XCTAssertEqual(retried.first?.pdfData, replacement)
    }

    func testReplacingOneInputBlocksTheCombinedContainer() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let urls = [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")]
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .combined
        await store.addDocuments(at: urls, selectLast: false)
        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertTrue(store.batchCanStart)
        try Data(contentsOf: makePDF(named: "c.pdf", pageCount: 2)).write(to: urls[1], options: .atomic)
        await store.startBatch()
        let requests = await provider.recordedRequests()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(store.batchFailedCount, 2)
        await store.retryFailedBatchItems()
        XCTAssertEqual(store.batchPhase, .ready)
        let retries = await provider.signCount()
        XCTAssertEqual(retries, 0)
    }

    func testQueueKeepsFirstMatchingIDAndOriginalURLsInSelectionOrder() async throws {
        let store = makeStore(provider: RecordingSigningProvider())
        let folder = makeTemporaryDirectory("batch-selection")
        let first = SigningSessionStore.SigningQueueItem(url: folder.appendingPathComponent("A.pdf"), status: .failed)
        let duplicate = SigningSessionStore.SigningQueueItem(url: first.url)
        let other = SigningSessionStore.SigningQueueItem(url: folder.appendingPathComponent("B.pdf"))
        store.queue = [first, duplicate, other]
        let newURL = folder.appendingPathComponent("folder/../C.pdf", isDirectory: false)
        let alias = folder.appendingPathComponent("./A.pdf", isDirectory: false)
        XCTAssertNotEqual(newURL, newURL.standardizedFileURL)

        let ids = await store.addDocuments(
            at: [other.url, newURL, alias, newURL.standardizedFileURL, first.url], selectLast: false)

        let added = try XCTUnwrap(store.queue.last)
        XCTAssertEqual(store.queue, [first, duplicate, other, added])
        XCTAssertEqual(added.url, newURL)
        XCTAssertEqual(ids, [other.id, added.id, first.id])
        XCTAssertNil(store.selectedQueueID)
        store.removeQueueItem(first.id)
        let remaining = await store.addDocuments(at: [alias], selectLast: false)
        XCTAssertEqual(remaining, [duplicate.id])
    }

    func testReselectionOpensLastDistinctInputAndRecordsOnlyNewFiles() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        store.settingsStore.settings.retainRecentDocuments = true
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        let third = makePDF(named: "third.pdf")
        let originalIDs = await store.addDocuments(at: [first, second], selectLast: false)
        let recents = store.recentDocumentStore.entries
        let alias = first.deletingLastPathComponent().appendingPathComponent("folder/../first.pdf")

        let ids = await store.addDocuments(at: [second, third, alias, third])

        let added = try XCTUnwrap(store.queue.last)
        XCTAssertEqual(store.queue.map(\.url), [first, second, third])
        XCTAssertEqual(ids, [originalIDs[1], added.id, originalIDs[0]])
        XCTAssertEqual(store.selectedQueueID, originalIDs[0])
        XCTAssertEqual(store.sourceURL, first)
        XCTAssertEqual(store.recentDocumentStore.entries.first?.displayName, "third.pdf")
        XCTAssertEqual(Array(store.recentDocumentStore.entries.dropFirst()), recents)
        let requests = await provider.signCount()
        XCTAssertEqual(requests, 0)
    }

    func testSignedQueueEntryCannotBeBypassedByReselectingAnAlias() async {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let first = makePDF(named: "signed.pdf")
        let other = makePDF(named: "other.pdf")
        let signed = SigningSessionStore.SigningQueueItem(url: first, status: .signed)
        let duplicate = SigningSessionStore.SigningQueueItem(url: first)
        store.queue = [signed, duplicate]
        let alias = first.deletingLastPathComponent().appendingPathComponent("./signed.pdf")

        await store.openDocuments([alias, other, first])

        XCTAssertFalse(store.batchCanStart)
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(store.queue.map(\.status), [.signed, .ready, .ready])
        XCTAssertEqual(store.batchItems.map(\.url), [other])
        XCTAssertEqual(store.batchItems.map(\.state), [.failed])
        let requests = await provider.signCount()
        XCTAssertEqual(requests, 0)
    }

    /// CHEVRON7_BENCHMARK_QUEUE=1 swift test -c release --filter testBenchmarkSigningQueue
    func testBenchmarkSigningQueue() async throws {
        guard ProcessInfo.processInfo.environment["CHEVRON7_BENCHMARK_QUEUE"] == "1" else {
            throw XCTSkip("Set CHEVRON7_BENCHMARK_QUEUE=1 to time large selections")
        }
        let folder = makeTemporaryDirectory("batch-benchmark")
        for size in [1, 10, 100, 500, 1_000] {
            let urls = (0..<size).map { folder.appendingPathComponent("Príloha číslo \($0).pdf", isDirectory: false) }
            let reversed = Array(urls.reversed())
            for _ in 0..<5 {
                let store = makeStore(provider: RecordingSigningProvider())
                let start = ContinuousClock.now
                let ids = await store.addDocuments(at: urls, selectLast: false)
                let added = ContinuousClock.now
                let repeated = await store.addDocuments(at: reversed, selectLast: false)
                let end = ContinuousClock.now
                XCTAssertEqual(store.queue.map(\.url), urls)
                XCTAssertEqual(store.queue.map(\.id), ids)
                XCTAssertEqual(repeated, Array(ids.reversed()))
                print("Queue: \(size) new in \(added - start), reselected in \(end - added)")
            }
        }
    }

    func testDropReviewsOnlyThisSelectionInItsOwnOrder() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let urls = ["C.pdf", "A.pdf", "B.pdf"].map { makePDF(named: $0) }
        await store.addDocuments(at: [urls[2], makePDF(named: "other.pdf")], selectLast: false)
        let sources = (urls + [urls[0]]).map { url in
            let source = NSItemProvider()
            source.registerFileRepresentation(forTypeIdentifier: UTType.pdf.identifier,
                                              fileOptions: .openInPlace, visibility: .all) { done in
                done(url, true, nil)
                return nil
            }
            return source
        }
        let loaded = await withCheckedContinuation { continuation in
            DroppedFileURL.loadSelection(sources) { continuation.resume(returning: $0) }
        }
        await store.openDocuments(try XCTUnwrap(loaded))
        XCTAssertEqual(store.batchItems.map(\.url.standardizedFileURL), urls.map(\.standardizedFileURL))
        XCTAssertTrue(store.batchCanStart)
        let count = await provider.signCount()
        XCTAssertEqual(count, 0)
        await store.openDocuments([makePDF(named: "late.pdf")])
        XCTAssertEqual(store.queue.count, 4)
        XCTAssertEqual(store.batchPhase, .ready)
        store.cancelBatch()
        await store.openDocuments([urls[0]])
        XCTAssertTrue(store.batchItems.isEmpty)
        XCTAssertEqual(store.step, .prepare)
    }

    func testPromisedDropSavesOutsideTheTemporaryCopy() async throws {
        let pdf = makePDF(named: "receipt.pdf")
        let source = NSItemProvider()
        source.registerFileRepresentation(forTypeIdentifier: UTType.pdf.identifier,
                                          fileOptions: [], visibility: .all) { done in
            done(pdf, false, nil)
            return nil
        }
        let loaded = await withCheckedContinuation { continuation in
            DroppedFileURL.loadSelection([source]) { continuation.resume(returning: $0) }
        }
        let copy = try XCTUnwrap(loaded?.first)
        XCTAssertNotEqual(copy, pdf)
        let store = makeStore(provider: RecordingSigningProvider())
        await store.loadDocument(at: copy)
        store.outputFormat = .embeddedPAdES
        await store.sign()

        let result = try XCTUnwrap(store.signedOutputURL, store.lastError ?? "")
        XCTAssertEqual(result.deletingLastPathComponent().resolvingSymlinksInPath().path,
                       store.settingsStore.outputDirectory.resolvingSymlinksInPath().path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.path))
    }

    func testFailedDropDoesNotReturnAPartialSelection() async {
        let pdf = NSItemProvider(contentsOf: makePDF(named: "good.pdf"))
        guard let pdf else { return XCTFail("No PDF provider") }
        let urls = await withCheckedContinuation { continuation in
            DroppedFileURL.loadSelection([pdf, NSItemProvider()]) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(urls)
    }

    func testReplacingAnInputInASeparateBatchStopsBeforeTheProvider() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let files = [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")]
        await store.openDocuments(files)
        XCTAssertTrue(store.batchCanStart)
        try Data(contentsOf: makePDF(named: "other.pdf", pageCount: 2)).write(to: files[0], options: .atomic)
        let started = Task { await store.startBatch() }
        let deadline = ContinuousClock.now + .seconds(30)
        while store.batchErrorDecisionRequest == nil && store.batchPhase != .completed && ContinuousClock.now < deadline {
            await Task.yield()
        }
        guard store.batchErrorDecisionRequest != nil else {
            store.cancelBatch()
            await started.value
            return XCTFail("No batch failure decision")
        }
        store.decideBatchFailure(.stopBatch)
        await started.value
        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .skipped])
        let count = await provider.signCount()
        XCTAssertEqual(count, 0)
    }

    func testOutputFormatPresentationLabelsMapToExistingFormats() {
        let pades = SigningOutputFormatPresentation.allCases.first { $0.label == "PAdES" }
        let asice = SigningOutputFormatPresentation.allCases.first { $0.label == "ASiC-E / XAdES" }

        XCTAssertNotNil(pades)
        XCTAssertNotNil(asice)

        if let pades {
            guard case .embeddedPAdES = pades.format else {
                return XCTFail("PAdES presentation must map to embedded PAdES output")
            }
        }
        if let asice {
            guard case .attachedASIC = asice.format else {
                return XCTFail("ASiC-E / XAdES presentation must map to attached ASiC output")
            }
        }
    }

    func testAIPromptPresetChoicesAreExactlyApproved() {
        XCTAssertEqual(
            AIPromptPreset.allCases.map(\.rawValue),
            [
                "Právne dokumenty",
                "Konzervatívna kontrola",
                "Podpisy a parafy",
                "Pečiatky a reliéfne prvky",
                "Vlastný prompt"
            ])
    }

    /// The signing screen sets up its visible signature once per opened document, keyed on
    /// `documentGeneration`; the key must stay put while the screen changes other state and
    /// move for every document, also one with the same byte count as the last.
    func testDocumentGenerationStaysForTheSameDocument() async {
        let provider = RecordingSigningProvider(identityRequiresPIN: false)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "steady.pdf")], selectLast: true)
        let document = store.document
        let generation = store.documentGeneration
        XCTAssertNotNil(document)

        store.signingPIN = "1234"
        store.includeVisibleSignature = true
        store.selectedIdentityID = "identity"
        store.signaturePage = 0
        store.includeQualifiedTimestamp.toggle()

        XCTAssertEqual(store.documentGeneration, generation)
        XCTAssertTrue(store.document === document)
    }

    func testDocumentGenerationChangesForEachDocument() async {
        let provider = RecordingSigningProvider(identityRequiresPIN: false)
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        await store.addDocuments(at: [first, second], selectLast: false)

        await store.selectQueueItem(store.queue[0].id)
        let firstGeneration = store.documentGeneration
        let firstSize = store.document?.dataRepresentation()?.count
        await store.selectQueueItem(store.queue[1].id)
        // The old key, the byte count, could not tell these two apart.
        XCTAssertEqual(store.document?.dataRepresentation()?.count, firstSize)
        XCTAssertNotEqual(store.documentGeneration, firstGeneration)
    }

    func testDocumentGenerationChangesWhenTheSameFileOpensAgain() async {
        let provider = RecordingSigningProvider(identityRequiresPIN: false)
        let store = makeStore(provider: provider)
        let url = makePDF(named: "again.pdf")
        await store.addDocuments(at: [url], selectLast: true)
        let generation = store.documentGeneration

        store.reset()
        await store.addDocuments(at: [url], selectLast: true)

        XCTAssertNotNil(store.document)
        XCTAssertNotEqual(store.documentGeneration, generation)
    }

    func testVisualBatchAllowsIdentityWithoutPIN() async {
        let provider = RecordingSigningProvider(identityRequiresPIN: false)
        let store = makeStore(provider: provider)
        let source = makePDF(named: "visual-no-pin.pdf")
        await store.addDocuments(at: [source], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.includeVisibleSignature = true
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 0,
            pageRect: CGRect(x: 350, y: 100, width: 180, height: 70),
            rotationDegrees: 0)

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .ready)
        // Unchanged for an identity that is not an eID: the batch card shows its PIN row for a stamp.
        XCTAssertTrue(store.batchNeedsPIN)
        await store.startBatch()
        XCTAssertEqual(store.batchItems.first?.state, .signed)
    }
    func testPDFAGraphicSignatureIsEmbeddedBeforeEngineSigning() async {
        let provider = RecordingSigningProvider(identityRequiresPIN: false)
        let store = makeStore(provider: provider)
        let source = makePDF(named: "pdfa-visual.pdf")
        await store.addDocuments(at: [source], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.outputFormat = .embeddedPAdES
        store.includeQualifiedTimestamp = false
        store.includeVisibleSignature = true
        store.convertToPDFA = true
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 0,
            pageRect: CGRect(x: 350, y: 100, width: 180, height: 70),
            rotationDegrees: 0)

        await store.prepareBatch(ids: store.queue.map(\.id))
        await store.startBatch()

        XCTAssertEqual(store.batchItems.first?.state, .signed)
        let visualStamps = await provider.requestVisualStamps()
        XCTAssertTrue(visualStamps.allSatisfy { $0 != nil })
    }

    func testCompactLayoutReachesSingleAndBatchRequests() async throws {
        let provider = RecordingSigningProvider(identityRequiresPIN: false)
        let store = makeStore(provider: provider)
        let certificate = SigningIdentityInfo(
            id: EngineBridgeSigningProvider.certificateIdentityPrefix + "1",
            label: "Test identity", issuerSummary: "Test issuer", requiresPIN: false)
        await store.addDocuments(at: [makePDF(named: "compact.pdf")], selectLast: true)
        store.identities = [certificate]
        store.selectedIdentityID = certificate.id
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES
        store.includeVisibleSignature = true
        store.visualSignatureLayout = .compact
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 0,
            pageRect: CGRect(x: 350, y: 100, width: 180, height: 70),
            rotationDegrees: 0)

        await store.sign()
        let recorded = await provider.recordedRequests()
        let single = try XCTUnwrap(recorded.first?.visualStamp, store.lastError ?? "")
        XCTAssertEqual(single.layout, .compact)

        let batchProvider = RecordingSigningProvider(identityRequiresPIN: false)
        let batch = makeStore(provider: batchProvider)
        await batch.addDocuments(at: [makePDF(named: "compact-batch.pdf")], selectLast: false)
        batch.identities = await batchProvider.availableIdentities()
        batch.selectedIdentityID = "identity"
        batch.includeQualifiedTimestamp = false
        batch.outputFormat = .embeddedPAdES
        batch.includeVisibleSignature = true
        batch.visualSignatureLayout = .compact
        batch.visualMarkArtwork = .nameAndTime
        batch.visualPlacement = store.visualPlacement
        await batch.prepareBatch(ids: batch.queue.map(\.id))
        XCTAssertEqual(batch.batchSettingsSnapshot?.visualSignatureLayout, .compact)
        await batch.startBatch()
        let stamps = await batchProvider.requestVisualStamps()
        let stamped = try XCTUnwrap(stamps.first ?? nil)
        XCTAssertEqual(stamped.layout, .compact)
    }



 
    func testMissingRequestedContainerDoesNotReportSuccessOrWriteThePDF() async {
        let store = makeStore(provider: RecordingSigningProvider(returnsContainer: false))
        let file = makePDF(named: "contract.pdf")
        await store.loadDocument(at: file)
        store.outputFormat = .attachedASIC

        await store.sign()

        XCTAssertNotNil(store.lastError)
        XCTAssertNil(store.signedOutputURL)
        XCTAssertEqual(store.queue.first?.status, .failed)
        let directory = file.deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["contract.pdf"])
    }

    func testFormatChangeDuringSigningKeepsTheRequestedOutputAndHistory() async throws {
        for format in [SigningOutputFormat.attachedASIC, .embeddedPAdES] {
            let source = makePDF(named: "contract.pdf")
            let original = try Data(contentsOf: source)
            let signedPDF = TestPDFBuilderApp.build(pages: [
                (CGSize(width: 612, height: 792), TestPDFBuilderApp.text("Synthetic result", at: CGPoint(x: 60, y: 120)))
            ])
            let provider = RecordingSigningProvider(embeddedPDF: signedPDF)
            let store = makeStore(provider: provider)
            let history = SignedDocumentStore(defaults: MemoryUserDefaults())
            store.signedDocumentStore = history
            await store.loadDocument(at: source)
            store.outputFormat = format
            store.includeQualifiedTimestamp = false
            store.includeVisibleSignature = false
            store.convertToPDFA = false
            store.identities.append(SigningIdentityInfo(
                id: "another", label: "Another identity", issuerSummary: "Test issuer", requiresPIN: false))
            let next: SigningOutputFormat = format == .attachedASIC ? .embeddedPAdES : .attachedASIC
            await provider.onSign { [weak store] in
                XCTAssertEqual(store?.isSigning, true)
                store?.outputFormat = next
                store?.chooseIdentity("another")
            }

            await store.sign()

            let requests = await provider.recordedRequests()
            XCTAssertEqual(requests.map(\.outputFormat), [format])
            XCTAssertEqual(requests.first?.identityID, "identity")
            XCTAssertEqual(store.selectedIdentityID, "identity")
            XCTAssertEqual(store.outputFormat, next)
            XCTAssertNil(store.lastError)
            XCTAssertEqual(store.step, .done)
            let saved = try XCTUnwrap(store.signedOutputURL)
            XCTAssertEqual(store.queue.first?.signedOutputURL, saved)
            XCTAssertEqual(history.entries.count, 1)
            XCTAssertEqual(history.entries.first?.path, saved.path)
            XCTAssertEqual(history.entries.first?.signatureLevel,
                           format == .attachedASIC ? "XAdES_BASELINE_B" : "PAdES_BASELINE_B")
            XCTAssertEqual(saved.pathExtension, format == .attachedASIC ? "asice" : "pdf")
            let bytes = try Data(contentsOf: saved)
            XCTAssertNotEqual(bytes, original)
            if format == .attachedASIC {
                XCTAssertEqual(bytes, store.result?.asicData)
            } else {
                XCTAssertEqual(bytes, signedPDF)
            }
            let files = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
            XCTAssertEqual(Set(files), [source.lastPathComponent, saved.lastPathComponent])

            store.applyReaderIdentities([try XCTUnwrap(store.identities.first { $0.id == "another" })])
            XCTAssertEqual(store.selectedIdentityID, "another")
            XCTAssertEqual(store.resultIdentity?.id, "identity")
            store.reset()
            XCTAssertNil(store.resultIdentity)
        }
    }

    func testSingleSignaturePreservesEarlierOutputsAndReportsTheActualFile() async throws {
        for ext in ["pdf", "asice"] {
            let store = makeStore(provider: RecordingSigningProvider())
            let source = makePDF(named: "contract.pdf")
            let existing = source.deletingLastPathComponent().appendingPathComponent("contract_podpisane.\(ext)")
            let original = Data("previous output".utf8)
            try original.write(to: existing)
            await store.loadDocument(at: source)
            store.outputFormat = ext == "pdf" ? .embeddedPAdES : .attachedASIC

            await store.sign()

            XCTAssertEqual(try Data(contentsOf: existing), original)
            let saved = try XCTUnwrap(store.signedOutputURL, store.lastError ?? "")
            XCTAssertEqual(saved.lastPathComponent, "contract_podpisane (2).\(ext)")
            XCTAssertEqual(store.queue.first?.signedOutputURL, saved)
            XCTAssertFalse(try Data(contentsOf: saved).isEmpty)
        }
    }

    func testBatchOutputCollisionUsesDeterministicSiblingWithoutReplacingExisting() async {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let source = makePDF(named: "collision.pdf")
        let existing = source.deletingLastPathComponent()
            .appendingPathComponent("collision_podpisane.pdf")
        let original = Data("existing output".utf8)
        XCTAssertTrue(FileManager.default.createFile(atPath: existing.path, contents: original))
        await store.addDocuments(at: [source], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(
            store.batchItems.first?.plannedOutputURL?.lastPathComponent,
            "collision_podpisane (2).pdf")
        await store.startBatch()

        XCTAssertEqual(store.batchItems.first?.state, .signed)
        XCTAssertEqual(
            store.batchItems.first?.outputURL?.lastPathComponent,
            "collision_podpisane (2).pdf")
        XCTAssertEqual(try? Data(contentsOf: existing), original)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: store.batchItems.first?.outputURL?.path ?? ""))
    }
    func testOutputResolverRejectsSymlinkDirectoryBeforeCanonicalization() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningBatchTests-\(UUID().uuidString)")
        let realDirectory = root.appendingPathComponent("real")
        let symlinkDirectory = root.appendingPathComponent("linked")
        let source = root.appendingPathComponent("source.pdf")
        try? FileManager.default.createDirectory(at: realDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try FileManager.default.createSymbolicLink(
                at: symlinkDirectory, withDestinationURL: realDirectory)
        } catch {
            return XCTFail("Could not create symlink test fixture: \(error)")
        }

        do {
            _ = try OutputService().reserveUniqueSibling(
                for: source, in: symlinkDirectory, outputExtension: "pdf")
            XCTFail("A symlink output directory must be rejected")
        } catch let error as OutputServiceError {
            guard case .unsafeTarget = error else {
                return XCTFail("Unexpected output resolver error: \(error)")
            }
        } catch {
            XCTFail("Unexpected output resolver error: \(error)")
        }
    }

    func testCancellationAfterProviderReturnsDoesNotLeaveUntrackedOutput() async {
        let provider = RecordingSigningProvider(delayedNames: ["second.pdf"])
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false

        store.outputFormat = .embeddedPAdES
        await store.prepareBatch(ids: store.queue.map(\.id))
        let task = Task { await store.startBatch() }
        while await provider.signCount() < 2 { await Task.yield() }
        store.cancelBatch()
        await task.value

        XCTAssertEqual(store.batchPhase, .cancelled)
        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .cancelled])
        let secondOutput = second.deletingLastPathComponent()
            .appendingPathComponent("second_podpisane.asice")
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondOutput.path))
        XCTAssertNil(store.batchItems[1].outputURL)
    }


    func testStampPageMissingInAShorterDocumentMovesToItsLastPageAndSays() async {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let onePage = makePDF(named: "one-page.pdf")
        let twoPages = makePDF(named: "two-pages.pdf", pageCount: 2)
        await store.addDocuments(at: [onePage, twoPages], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.includeVisibleSignature = true
        store.outputFormat = .embeddedPAdES
        store.signingPIN = "1234"
        // Page 2 of a three-page preview: not the last page, so the number counts.
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 1,
            pageRect: CGRect(x: 10, y: 20, width: 100, height: 50),
            rotationDegrees: 0)
        store.visualPlacementPageCount = 3
        store.signatureRect = NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchItems.map(\.state), [.pending, .pending])
        XCTAssertTrue(store.batchCanStart)
        XCTAssertEqual(store.batchItems.map(\.stampPageIndex), [0, 1])
        XCTAssertEqual(store.batchItems[0].stampNote,
                       "Vizuálny podpis: posledná strana (1), dokument nemá stranu 2.")
        XCTAssertNil(store.batchItems[1].stampNote)

        await store.startBatch()

        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .signed])
        let stamps = await provider.requestVisualStamps()
        XCTAssertEqual(stamps.map { $0?.pageIndex }, [0, 1])
    }

    /// The owner's batch of 2026-12-17: the stamp sat on the last page of a long guide
    /// (the default place), and two shorter court documents were refused. Every document
    /// now takes it on its own last page, whatever its rotation or boxes.
    func testStampOnTheLastPageGoesToEveryDocumentsLastPage() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let guide = makePDF(named: "guide.pdf", pageCount: 12)
        let notice = makeShapedPDF(named: "notice.pdf", pages: Array(repeating: .init(), count: 5))
        let proposal = makeShapedPDF(named: "proposal.pdf", pages: [
            .init(rotation: 90),
            .init(cropBox: CGRect(x: 40, y: 50, width: 520, height: 700), rotation: 270),
        ])
        await store.addDocuments(at: [guide, notice, proposal], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.includeVisibleSignature = true
        store.outputFormat = .embeddedPAdES
        store.signingPIN = "1234"
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 11,
            pageRect: CGRect(x: 200, y: 300, width: 210, height: 90),
            rotationDegrees: 0)
        store.visualPlacementPageCount = 12
        let normalized = NormalizedRect(x: 0.33, y: 0.51, width: 0.34, height: 0.11)
        store.signatureRect = normalized

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchItems.map(\.state), [.pending, .pending, .pending])
        XCTAssertNil(store.batchItems.compactMap(\.errorMessage).first)
        XCTAssertTrue(store.batchCanStart)
        XCTAssertEqual(store.batchItems.map(\.stampPageIndex), [11, 4, 1])
        XCTAssertEqual(store.batchItems.map(\.stampNote), [
            nil,
            "Vizuálny podpis: posledná strana (5).",
            "Vizuálny podpis: posledná strana (2).",
        ])

        await store.startBatch()

        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .signed, .signed])
        let stamps = await provider.requestVisualStamps()
        XCTAssertEqual(stamps.map { $0?.pageIndex }, [11, 4, 1])
        XCTAssertTrue(stamps.allSatisfy { $0?.normalizedRect == normalized })
    }

    func testAttachedContainerStampInksTheResolvedPageOfEachDocument() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let long = makePDF(named: "long.pdf", pageCount: 4)
        let short = makePDF(named: "short.pdf", pageCount: 2)
        await store.addDocuments(at: [long, short], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.includeVisibleSignature = true
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .perDocument
        store.convertToPDFA = false
        store.signingPIN = "1234"
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 3,
            pageRect: CGRect(x: 200, y: 300, width: 210, height: 90),
            rotationDegrees: 0)
        store.visualPlacementPageCount = 4
        store.signatureRect = NormalizedRect(x: 0.3, y: 0.4, width: 0.4, height: 0.15)

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertTrue(store.batchCanStart, store.batchItems.compactMap(\.errorMessage).joined())
        await store.startBatch()

        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .signed])
        let requests = await provider.recordedRequests()
        XCTAssertEqual(requests.count, 2)
        let inked = try requests.map { request -> [Bool] in
            let document = try XCTUnwrap(PDFDocument(data: request.pdfData))
            return (0..<document.pageCount).map { hasInk(on: document.page(at: $0)) }
        }
        XCTAssertEqual(inked, [[false, false, false, true], [false, true]])
    }

    func testDocumentThatCannotTakeTheStampOffersToSignWithoutIt() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.includeVisibleSignature = true
        store.outputFormat = .embeddedPAdES
        store.signingPIN = "1234"
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 0,
            pageRect: CGRect(x: 200, y: 300, width: 210, height: 90),
            rotationDegrees: 0)
        store.visualPlacementPageCount = 1
        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertTrue(store.batchCanStart)

        // A page the stamp cannot use, as the preflight marks it.
        store.batchItems[1].state = .failed
        store.batchItems[1].errorMessage = "Cieľová strana PDF nemá platné rozmery."
        store.batchItems[1].stampUnavailable = true
        store.batchItems[1].plannedOutputURL = nil
        XCTAssertFalse(store.batchCanStart)

        store.signBatchItemWithoutVisualStamp(store.batchItems[1].id)

        XCTAssertEqual(store.batchItems.map(\.state), [.pending, .pending])
        XCTAssertNotNil(store.batchItems[1].plannedOutputURL)
        XCTAssertEqual(store.batchItems[1].stampNote, "Bez vizuálneho podpisu, podľa vašej voľby.")
        XCTAssertTrue(store.batchCanStart)
        await store.startBatch()
        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .signed])
        let stamps = await provider.requestVisualStampPresence()
        XCTAssertEqual(stamps, [true, false])
    }

    func testResolveBatchStampPage() {
        typealias Store = SigningSessionStore
        // The last page stays the last page.
        XCTAssertEqual(Store.resolveBatchStampPage(
            chosenPageIndex: 11, chosenDocumentPageCount: 12, targetPageCount: 5).pageIndex, 4)
        XCTAssertEqual(Store.resolveBatchStampPage(
            chosenPageIndex: 0, chosenDocumentPageCount: 1, targetPageCount: 3).pageIndex, 2)
        XCTAssertNil(Store.resolveBatchStampPage(
            chosenPageIndex: 4, chosenDocumentPageCount: 5, targetPageCount: 5).note)
        // Another page keeps its number while the document has it.
        XCTAssertEqual(Store.resolveBatchStampPage(
            chosenPageIndex: 0, chosenDocumentPageCount: 3, targetPageCount: 7).pageIndex, 0)
        XCTAssertEqual(Store.resolveBatchStampPage(
            chosenPageIndex: 2, chosenDocumentPageCount: 6, targetPageCount: 2).pageIndex, 1)
        // Without the preview's length the number counts, clamped to the document.
        XCTAssertEqual(Store.resolveBatchStampPage(
            chosenPageIndex: 3, chosenDocumentPageCount: nil, targetPageCount: 2).pageIndex, 1)
    }

    func testBatchVisualSigningUsesNormalizedPlacementWithoutPixelRect() async {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf", pageCount: 2)
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.includeVisibleSignature = true
        store.outputFormat = .embeddedPAdES
        store.signingPIN = "1234"
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 0,
            pageRect: CGRect(x: 700, y: 800, width: 120, height: 60),
            rotationDegrees: 0)
        let normalized = NormalizedRect(x: 0.25, y: 0.35, width: 0.4, height: 0.12)
        store.signatureRect = normalized

        await store.prepareBatch(ids: store.queue.map(\.id))
        await store.startBatch()

        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .signed])
        let stamps = await provider.requestVisualStamps()
        XCTAssertEqual(stamps.count, 2)
        XCTAssertTrue(stamps.allSatisfy { $0?.pdfPageRect == nil })
        XCTAssertTrue(stamps.allSatisfy { $0?.normalizedRect == normalized })
    }


    func testBatchSelectionKeepsFirstQueueMatchAndRequestedOrder() async {
        let store = makeStore(provider: RecordingSigningProvider())
        let first = SigningSessionStore.SigningQueueItem(url: makePDF(named: "first.pdf"))
        let second = SigningSessionStore.SigningQueueItem(url: makePDF(named: "second.pdf"))
        let duplicate = SigningSessionStore.SigningQueueItem(id: first.id, url: second.url, status: .signed)
        let alias = SigningSessionStore.SigningQueueItem(url: first.url.standardizedFileURL)
        store.queue = [first, duplicate, second, alias]

        await store.prepareBatch(ids: [second.id, first.id, alias.id, first.id])

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchItems.map(\.id), [second.id, first.id])
        XCTAssertEqual(store.batchItems.map(\.url), [second.url, first.url])
    }

    func testBatchMissingIDsBlockTheSelectionInRequestedOrder() async {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let item = SigningSessionStore.SigningQueueItem(url: makePDF(named: "selected.pdf"))
        let missing = [UUID(), UUID()]
        store.queue = [item]

        await store.prepareBatch(ids: [missing[0], item.id, missing[1]])

        XCTAssertEqual(store.batchPhase, .idle)
        XCTAssertEqual(store.batchItems.map(\.state), [.failed])
        XCTAssertEqual(store.lastError?.components(separatedBy: " ").filter { UUID(uuidString: $0) != nil },
                       missing.map(\.uuidString))
        let inspections = await provider.bulkInspectionCount()
        XCTAssertEqual(inspections, 0)
    }

    func testBatchMatchesInspectionToCurrentRowsAfterAwait() async {
        let provider = RecordingSigningProvider(
            availableDelayNanoseconds: 50_000_000,
            inputInspectionByName: ["second.pdf": .unavailable(detail: "Offline")])
        let store = makeStore(provider: provider)
        let urls = [makePDF(named: "first.pdf"), makePDF(named: "second.pdf")]
        let ids = await store.addDocuments(at: urls, selectLast: false)
        let task = Task { await store.prepareBatch(ids: ids) }
        while !(await provider.availableStarted()) { await Task.yield() }
        store.batchItems.reverse()
        await task.value

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchItems.map(\.id), ids.reversed())
        XCTAssertEqual(store.batchItems.first?.inputSignatureState, .unavailable)
        XCTAssertEqual(store.batchItems.first?.inputSignatureDetail, "Offline")
        XCTAssertNotEqual(store.batchItems.last?.inputSignatureState, .unavailable)
    }

    func testPrepareBatchDeduplicatesURLsAndSnapshotsSettings() async {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        await store.addDocuments(at: [first], selectLast: false)
        let duplicate = SigningSessionStore.SigningQueueItem(url: first.standardizedFileURL)
        store.queue.append(duplicate)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchItems.count, 1)
        XCTAssertEqual(store.batchSettingsSnapshot?.outputFormat, .embeddedPAdES)
        XCTAssertFalse(store.batchSettingsSnapshot?.includeQualifiedTimestamp ?? true)
    }
    func testPrepareBatchUsesOneBulkSignatureInspectionAndAllowsUnknownResults() async {
        let unknown = InputSignatureInspectionResult.completed(signatures: [
            DocumentSignatureInfo(
                id: "unknown",
                signerDisplayName: "Unknown",
                state: .indeterminate)
        ])
        let provider = RecordingSigningProvider(inputInspectionByName: [
            "first.pdf": unknown,
            "second.pdf": unknown
        ])
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))

        let bulkInspectionCount = await provider.bulkInspectionCount()
        XCTAssertEqual(bulkInspectionCount, 1)
        XCTAssertEqual(store.batchItems.map(\.inputSignatureState), [.unknown, .unknown])
        XCTAssertEqual(store.batchPhase, .ready)
    }

    func testPrepareBatchAllowsUnavailableValidationService() async {
        let provider = RecordingSigningProvider(inputInspectionByName: [
            "offline.pdf": .unavailable(detail: "Trust list nie je dostupný.")
        ])
        let store = makeStore(provider: provider)
        let url = makePDF(named: "offline.pdf")
        await store.addDocuments(at: [url], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchItems.first?.inputSignatureState, .unavailable)
        XCTAssertEqual(store.batchPhase, .ready)
    }


    func testPreflightChecksEvenTheLastDocumentInALongBatch() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let root = makeTemporaryDirectory("batch-preflight")
        let pdf = TestPDFBuilderApp.typicalContractPDF()
        let urls = try (1...64).map { index in
            let url = root.appending(path: "Document-\(index).pdf")
            try pdf.write(to: url)
            return url
        }
        await store.addDocuments(at: urls, selectLast: false)
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES
        let last = try XCTUnwrap(store.queue.last)
        try FileManager.default.removeItem(at: last.url)

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchItems.count, urls.count)
        XCTAssertEqual(store.batchItems.compactMap(\.reviewedDigest).count, urls.count - 1)
        XCTAssertEqual(store.batchItems.last?.id, last.id)
        XCTAssertEqual(store.batchItems.last?.state, .failed)
        XCTAssertFalse(store.batchCanStart)
        let requests = await provider.signCount()
        XCTAssertEqual(requests, 0)
    }

    func testUnreadablePDFBlocksBatchBeforeProviderSign() async {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningBatchTests-\(UUID().uuidString).pdf")
        FileManager.default.createFile(atPath: url.path, contents: Data("not a PDF".utf8))
        await store.addDocuments(at: [url], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .idle)
        XCTAssertEqual(store.batchItems.first?.state, .failed)
        let signCount = await provider.signCount()
        XCTAssertEqual(signCount, 0)
    }
    func testUnreadablePDFDoesNotBlockValidBatchItem() async {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let invalid = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningBatchTests-\(UUID().uuidString).pdf")
        FileManager.default.createFile(atPath: invalid.path, contents: Data("not a PDF".utf8))
        let valid = makePDF(named: "valid.pdf")
        await store.addDocuments(at: [invalid, valid], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES
 


        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .pending])
        let signCountBeforeStart = await provider.signCount()
        XCTAssertEqual(signCountBeforeStart, 0)

        await store.startBatch()

        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .signed])
        let signCountAfterStart = await provider.signCount()
        XCTAssertEqual(signCountAfterStart, 1)
        let requestNames = await provider.requestNames()
        XCTAssertEqual(requestNames, ["valid.pdf"])
    }
    func testSignedOrConflictedInputIsNotSentToProvider() async {
        let conflict = InputSignatureInspectionResult(
            state: .invalid,
            signatures: [
                DocumentSignatureInfo(
                    id: "conflict",
                    signerDisplayName: "Konfliktný podpis",
                    state: .invalid,
                    detail: "Konflikt podpisu")
            ],
            oldestQualifiedTimestamp: nil,
            detail: "Vstup obsahuje neplatný alebo konfliktný podpis.")
        let provider = RecordingSigningProvider(inputInspectionByName: ["conflicted.pdf": conflict])
        let store = makeStore(provider: provider)
        let conflicted = makePDF(named: "conflicted.pdf")
        let clean = makePDF(named: "clean.pdf")
        await store.addDocuments(at: [conflicted, clean], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .pending])
        XCTAssertEqual(store.batchItems.first?.inputSignatureState, .invalid)
        XCTAssertEqual(store.batchItems.first?.inputSignatureDetail, conflict.detail)
        let signCountBeforeStart = await provider.signCount()
        XCTAssertEqual(signCountBeforeStart, 0)

        await store.startBatch()

        let requestNames = await provider.requestNames()
        XCTAssertEqual(requestNames, ["clean.pdf"])

    }

    func testBatchPDFASigningFailureDoesNotSubmitTheOriginal() async throws {
        let provider = RecordingSigningProvider(failOnceNames: ["first.pdf"])
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let original = try Data(contentsOf: first)
        await store.addDocuments(at: [first, makePDF(named: "second.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.includeVisibleSignature = false
        store.convertToPDFA = true
        store.outputFormat = .attachedASIC
        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchPhase, .ready)

        let task = Task { await store.startBatch() }
        while store.batchErrorDecisionRequest == nil && (store.batchPhase == .ready || store.batchPhase == .signing) {
            await Task.yield()
        }
        XCTAssertEqual(store.batchErrorDecisionRequest?.itemID, store.batchItems.first?.id)
        store.decideBatchFailure(.stopBatch)
        await task.value

        let requests = await provider.recordedRequests()
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.filename, "first.pdf")
        XCTAssertNotEqual(request.pdfData, original)
        XCTAssertTrue(PDFAValidator().validate(request.pdfData).isValid)
        XCTAssertEqual(request.extraFiles.first?.data, request.pdfData)
        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .skipped])
        XCTAssertEqual(store.queue.map(\.status), [.failed, .ready])
        XCTAssertTrue(store.batchOutputs.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: first.deletingLastPathComponent().path),
                       ["first.pdf"])
    }

    func testCancelledBatchNeverDispatchesAPreparedRequest() async {
        for packaging in [AppSettings.BatchASiCPackaging.perDocument, .combined] {
            let provider = RecordingSigningProvider()
            let store = makeStore(provider: provider)
            await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
            store.identities = await provider.availableIdentities()
            store.selectedIdentityID = "identity"
            store.outputFormat = .attachedASIC
            store.batchASiCPackaging = packaging
            await store.prepareBatch(ids: store.queue.map(\.id))
            XCTAssertEqual(store.batchPhase, .ready)

            let task = Task { await store.startBatch() }
            task.cancel()
            await task.value

            let count = await provider.signCount()
            XCTAssertEqual(count, 0)
            XCTAssertEqual(store.batchPhase, .cancelled)
            XCTAssertEqual(store.batchItems.map(\.state), [.cancelled, .cancelled])
            XCTAssertNil(store.batchErrorDecisionRequest)
            XCTAssertTrue(store.batchOutputs.isEmpty)
        }
    }

    func testFailureDecisionContinueProcessesFollowingItems() async {
        let provider = RecordingSigningProvider(failingNames: ["first.pdf"])
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))
        let task = Task { await store.startBatch() }
        while store.batchErrorDecisionRequest == nil { await Task.yield() }
        store.decideBatchFailure(.continueBatch)
        await task.value

        XCTAssertEqual(store.batchPhase, .completed)
        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .signed])
        let signCount = await provider.signCount()
        XCTAssertEqual(signCount, 2)
    }
    func testFailureDecisionStopSkipsRemainingItemsAndPreservesQueueStates() async {
        let provider = RecordingSigningProvider(failingNames: ["first.pdf"])
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))
        let task = Task { await store.startBatch() }
        while store.batchErrorDecisionRequest == nil { await Task.yield() }
        store.decideBatchFailure(.stopBatch)
        await task.value

        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .skipped])
        XCTAssertEqual(store.queue.map(\.status), [.failed, .ready])
    }

    func testCancellationPreservesCompletedOutputAndQueueState() async {
        let provider = RecordingSigningProvider(delayedNames: ["second.pdf"])
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))
        let task = Task { await store.startBatch() }
        while await provider.signCount() < 2 { await Task.yield() }
        store.cancelBatch()
        await task.value

        XCTAssertEqual(store.batchPhase, .cancelled)
        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .cancelled])
        XCTAssertNotNil(store.batchItems[0].outputURL)
        XCTAssertEqual(store.queue.map(\.status), [.signed, .ready])
    }

    func testMainWindowStopKeepsAnUnconfirmedItemOutOfSignAll() async {
        await checkStoppedSignature(combined: false)
    }

    func testMainWindowStopKeepsAnUnconfirmedContainerOutOfSignAll() async {
        await checkStoppedSignature(combined: true)
    }

    private func checkStoppedSignature(combined: Bool) async {
        let provider = RecordingSigningProvider(unconfirmedOnceNames: ["first.pdf"])
        let store = makeStore(provider: provider)
        let names = ["first.pdf", "second.pdf", "third.pdf"]
        await store.addDocuments(at: names.map { makePDF(named: $0) }, selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = combined ? .attachedASIC : .embeddedPAdES
        store.batchASiCPackaging = combined ? .combined : .perDocument
        await store.prepareBatch(ids: store.queue.map(\.id))
        await provider.holdReply(true)
        let batch = Task { await store.startBatch() }
        let deadline = ContinuousClock.now + .seconds(5)
        while await provider.signCount() == 0 && ContinuousClock.now < deadline { await Task.yield() }
        store.stopBatchAfterCurrent()
        XCTAssertFalse(store.canOpenDocuments)
        await provider.holdReply(false)
        await batch.value
        XCTAssertNil(store.batchErrorDecisionRequest)
        XCTAssertEqual(store.batchCounts.retryable, 0)
        XCTAssertEqual(store.batchCounts.unconfirmed, combined ? 3 : 1)
        XCTAssertEqual(store.queue.map(\.status), combined
            ? [.unconfirmed, .unconfirmed, .unconfirmed] : [.unconfirmed, .ready, .ready])
        let ids = store.unsignedQueueItems.map(\.id)
        if ids.count > 1 {
            await store.prepareBatch(ids: ids)
            await store.startBatch()
        }
        let requests = await provider.recordedRequests()
        XCTAssertEqual(requests.flatMap { $0.extraFiles.map(\.path) }, names)
    }

    func testMainWindowStopAfterDispatchPreventsPDFAFallback() async {
        let provider = RecordingSigningProvider(failOnceNames: ["first.pdf"])
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "first.pdf"), makePDF(named: "second.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES
        store.convertToPDFA = true
        await store.prepareBatch(ids: store.queue.map(\.id))
        await provider.holdReply(true)
        let batch = Task { await store.startBatch() }
        let deadline = ContinuousClock.now + .seconds(5)
        while await provider.signCount() == 0 && ContinuousClock.now < deadline { await Task.yield() }
        store.stopBatchAfterCurrent()
        await provider.holdReply(false)
        await batch.value
        let attempts = await provider.requestNames()
        XCTAssertEqual(attempts, ["first.pdf"])
        XCTAssertEqual(store.queue.map(\.status), [.failed, .ready])
    }

    func testMainWindowStopBeforeDispatchSignsNothing() async {
        await checkCancelledAtHandoff(stopInWindow: true)
    }

    func testCancellingTheTaskAtKeyboardHandoffSignsNothing() async {
        await checkCancelledAtHandoff(stopInWindow: false)
    }

    private func checkCancelledAtHandoff(stopInWindow: Bool) async {
        for combined in [true, false] {
            let eid = SigningIdentityInfo(id: "engine-cert:eid", label: "Test", issuerSummary: "Test",
                                          usesProtectedAuthenticationPath: true)
            let provider = RecordingSigningProvider(availableIdentity: eid)
            let store = makeStore(provider: provider)
            let handoff = CountingHandoff()
            store.middlewareInput = handoff
            await store.addDocuments(at: [makePDF(named: "first.pdf"), makePDF(named: "second.pdf")], selectLast: false)
            store.identities = await provider.availableIdentities()
            store.selectedIdentityID = eid.id
            store.includeQualifiedTimestamp = false
            store.outputFormat = combined ? .attachedASIC : .embeddedPAdES
            store.batchASiCPackaging = combined ? .combined : .perDocument
            await store.prepareBatch(ids: store.queue.map(\.id))
            XCTAssertTrue(store.batchCanStart, store.lastError ?? "")
            let previousHandoffs = handoff.begins
            handoff.onBegin = { [weak store] in
                if stopInWindow {
                    store?.stopBatchAfterCurrent()
                } else {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            // Cancel only the child that performs the batch, leaving the test task alive.
            await Task { await store.startBatch() }.value
            XCTAssertEqual(handoff.begins, previousHandoffs + 1)
            let count = await provider.signCount()
            XCTAssertEqual(count, 0, "combined: \(combined)")
            XCTAssertEqual(store.batchPhase, .cancelled)
            XCTAssertEqual(store.queue.map(\.status), [.ready, .ready])
        }
    }

    func testUnconfirmedSignatureNeedsReviewBeforeAnotherAttempt() async {
        let provider = RecordingSigningProvider(unconfirmedOnceNames: ["unknown.pdf"])
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "unknown.pdf")])
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        await store.sign()
        XCTAssertFalse(store.canSign)
        await store.sign()
        let attempts = await provider.requestNames()
        XCTAssertEqual(attempts, ["unknown.pdf"])
        guard let id = store.unconfirmedDocumentID else { return XCTFail("No pending review") }
        store.confirmSignatureReview(for: UUID())
        XCTAssertFalse(store.canSign)
        store.confirmSignatureReview(for: id)
        XCTAssertTrue(store.canSign)
        let reviewed = await provider.signCount()
        XCTAssertEqual(reviewed, 1)
        await store.sign()
        XCTAssertEqual(store.step, .done)
        let signed = await provider.signCount()
        XCTAssertEqual(signed, 2)
    }

    func testUnconfirmedSingleSignatureIsExcludedFromSignAll() async {
        let provider = RecordingSigningProvider(unconfirmedOnceNames: ["unknown.pdf"])
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "unknown.pdf")])
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        await store.sign()
        XCTAssertEqual(store.lastError, SigningError.signatureOutcomeUnknown.localizedDescription)
        await store.addDocuments(at: [makePDF(named: "b.pdf"), makePDF(named: "c.pdf")], selectLast: false)
        XCTAssertEqual(store.unsignedQueueItems.map(\.displayName), ["b.pdf", "c.pdf"])
        await store.prepareBatch(ids: store.unsignedQueueItems.map(\.id))
        await store.startBatch()
        let attempts = await provider.requestNames()
        XCTAssertEqual(attempts, ["unknown.pdf", "b.pdf", "c.pdf"])
    }

    func testBatchRetryExcludesUnconfirmedSignatures() async {
        let provider = RecordingSigningProvider(
            failingNames: ["refused.pdf"], unconfirmedOnceNames: ["unknown.pdf"])
        let store = makeStore(provider: provider)
        let names = ["unknown.pdf", "refused.pdf", "ok.pdf"]
        await store.addDocuments(at: names.map { makePDF(named: $0) }, selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES
        await store.prepareBatch(ids: store.queue.map(\.id))
        let task = Task { await store.startBatch() }
        for name in names.prefix(2) {
            let deadline = ContinuousClock.now + .seconds(5)
            while store.batchErrorDecisionRequest == nil && ContinuousClock.now < deadline {
                await Task.yield()
            }
            guard let decision = store.batchErrorDecisionRequest else {
                store.cancelBatch()
                await task.value
                return XCTFail("No batch failure decision")
            }
            XCTAssertEqual(decision.displayName, name)
            store.decideBatchFailure(.continueBatch)
        }
        await task.value
        XCTAssertEqual(store.unsignedQueueItems.map(\.displayName), ["refused.pdf"])
        XCTAssertEqual(store.batchFailedCount, 2)
        XCTAssertEqual(store.batchCounts.retryable, 1)
        XCTAssertEqual(store.batchCounts.unconfirmed, 1)
        await provider.setFailingNames([])
        await store.retryFailedBatchItems()
        let attempts = await provider.requestNames()
        XCTAssertEqual(attempts, names + ["refused.pdf"])
        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .signed, .signed])
        XCTAssertEqual(store.batchItems.map(\.signatureUnconfirmed), [true, false, false])
        XCTAssertEqual(store.batchCounts.retryable, 0)
        XCTAssertEqual(store.batchCounts.unconfirmed, 1)
        XCTAssertFalse(store.batchItems.contains(where: \.canRetry))
        XCTAssertEqual(store.batchItems.first?.errorMessage, SigningError.signatureOutcomeUnknown.localizedDescription)
        XCTAssertNil(store.batchItems.first?.outputURL)
    }

    func testCombinedRetryExcludesEveryDocumentInAnUnconfirmedContainer() async {
        let provider = RecordingSigningProvider(unconfirmedOnceNames: ["a.pdf"])
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .combined
        await store.prepareBatch(ids: store.queue.map(\.id))
        await store.startBatch()
        XCTAssertTrue(store.unsignedQueueItems.isEmpty)
        await store.retryFailedBatchItems()
        let requests = await provider.recordedRequests()
        XCTAssertEqual(requests.map { $0.extraFiles.map(\.path) }, [["a.pdf", "b.pdf"]])
        XCTAssertEqual(store.queue.map(\.status), [.unconfirmed, .unconfirmed])
        XCTAssertTrue(store.batchItems.allSatisfy(\.signatureUnconfirmed))
        XCTAssertFalse(store.batchItems.contains(where: \.canRetry))
        XCTAssertTrue(store.batchItems.allSatisfy {
            $0.errorMessage == SigningError.signatureOutcomeUnknown.localizedDescription && $0.outputURL == nil
        })
        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertFalse(store.batchCanStart)
        await store.startBatch()
        let count = await provider.signCount()
        XCTAssertEqual(count, 1)
    }

    func testRetryProcessesFailedItemsOnly() async {
        let provider = RecordingSigningProvider(failingNames: ["first.pdf"])
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))
        let task = Task { await store.startBatch() }
        while store.batchErrorDecisionRequest == nil { await Task.yield() }
        store.decideBatchFailure(.continueBatch)
        await task.value
        await provider.setFailingNames([])
        await store.retryFailedBatchItems()
        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .signed])
        let signCount = await provider.signCount()
        XCTAssertEqual(signCount, 3)
    }

    func testPINIsValidatedOnceAndReusedForBatch() async {
        let provider = RecordingSigningProvider(identityRequiresPIN: true)
        let store = makeStore(provider: provider)
        let first = makePDF(named: "first.pdf")
        let second = makePDF(named: "second.pdf")
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES
        store.signingPIN = "1234"
        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchPhase, .ready, store.lastError ?? "batch did not become ready")
        await provider.onSign { [weak store] in
            store?.signingPIN = "5678"
            await store?.resolveCertificateForPreview(force: true)
        }
        await store.startBatch()
        let resolveCount = await provider.resolveCount()
        let requestPINs = await provider.requestPINs()
        XCTAssertEqual(resolveCount, 1)
        XCTAssertEqual(requestPINs, ["1234", "1234"])
    }
 
 
    /// An eID takes its BOK in the eID client's window: the batch takes the certificate
    /// already known (the visible stamp's signer name) and signs without a PIN typed here, and never
    /// sends one to the engine.
    func testEIDBatchNeedsNoPIN() async {
        let eid = SigningIdentityInfo(
            id: "engine-cert:eid", label: "Ján Tester", issuerSummary: "Disig SVK eID ACA2",
            isQualified: true, requiresPIN: false, usesProtectedAuthenticationPath: true)
        let provider = RecordingSigningProvider(availableIdentity: eid)
        let store = makeStore(provider: provider)
        let handoff = CountingHandoff()
        store.middlewareInput = handoff
        await store.addDocuments(at: [makePDF(named: "eid-batch.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = eid.id
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES
        store.includeVisibleSignature = true
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 0,
            pageRect: CGRect(x: 350, y: 100, width: 180, height: 70),
            rotationDegrees: 0)

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .ready, store.lastError ?? "batch did not become ready")
        XCTAssertEqual(store.batchSettingsSnapshot?.includeVisibleSignature, true)
        XCTAssertFalse(store.batchNeedsPIN)
        let resolveCount = await provider.resolveCount()
        XCTAssertEqual(resolveCount, 0, "A known eID is not read again: every read is one BOK entry.")
        await store.startBatch()
        XCTAssertEqual(store.batchItems.first?.state, .signed)
        let requestPINs = await provider.requestPINs()
        XCTAssertEqual(requestPINs, [nil])
        // The certificate read and the signature each hand the keyboard to the BOK window.
        XCTAssertEqual(handoff.begins, 1)
    }

    func testSyntheticIdentityIsReplacedByResolvedCertificate() async {
        let resolved = SigningIdentityInfo(
            id: "engine-cert:authoritative",
            label: "Reálny certifikát",
            issuerSummary: "Test issuer",
            isQualified: true,
            requiresPIN: true)
        let provider = RecordingSigningProvider(
            availableIdentity: SigningIdentityInfo(
                id: "engine:eid",
                label: "Pripojená karta",
                issuerSummary: "Zadajte PIN",
                isQualified: true,
                requiresPIN: true),
            resolvedIdentities: [resolved])
        let store = makeStore(provider: provider)
        let url = makePDF(named: "synthetic.pdf")
        await store.addDocuments(at: [url], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "engine:eid"
        store.includeQualifiedTimestamp = false
        store.signingPIN = "1234"

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.selectedIdentityID, resolved.id)
        XCTAssertEqual(store.batchSettingsSnapshot?.selectedIdentityID, resolved.id)
        XCTAssertEqual(store.batchSettingsSnapshot?.identityLabel, resolved.label)
    }

    func testChangingPINDuringBatchDiscoveryInvalidatesPreflight() async {
        let provider = RecordingSigningProvider(identityRequiresPIN: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "preflight.pdf")], selectLast: false)
        store.signingPIN = "1234"
        await provider.onResolve { [weak store] pin in
            XCTAssertEqual(pin, "1234")
            store?.signingPIN = "5678"
        }

        await store.prepareBatch(ids: store.queue.map(\.id))
        await store.startBatch()

        XCTAssertEqual(store.batchPhase, .idle)
        XCTAssertNil(store.batchSettingsSnapshot)
        XCTAssertTrue(store.lastError?.contains("PIN") == true)
        let count = await provider.signCount()
        XCTAssertEqual(count, 0)
    }

    func testChangingPINInvalidatesReadyBatchSnapshot() async {
        let provider = RecordingSigningProvider(identityRequiresPIN: true)
        let store = makeStore(provider: provider)
        let url = makePDF(named: "pin-drift.pdf")
        await store.addDocuments(at: [url], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.signingPIN = "1234"

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchSettingsSnapshot?.selectedIdentityID, "identity")

        store.signingPIN = "5678"

        XCTAssertEqual(store.batchPhase, .idle)
        XCTAssertNil(store.batchSettingsSnapshot)
    }

    func testProviderIdentityDiscoveryIsAuthoritative() async {
        let provider = RecordingSigningProvider(identityAvailable: false)
        let store = makeStore(provider: provider)
        let url = makePDF(named: "first.pdf")
        await store.addDocuments(at: [url], selectLast: false)
        store.identities = [SigningIdentityInfo(
            id: "identity", label: "Stale identity", issuerSummary: "Stale")]
        store.selectedIdentityID = "identity"

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchPhase, .idle)
        XCTAssertTrue(store.lastError?.contains("certifikát") == true)
        let signCount = await provider.signCount()
        XCTAssertEqual(signCount, 0)
    }

    func testCancelledPreflightCannotOverwriteCancelledState() async {
        let provider = RecordingSigningProvider(availableDelayNanoseconds: 50_000_000)
        let store = makeStore(provider: provider)
        let url = makePDF(named: "first.pdf")
        await store.addDocuments(at: [url], selectLast: false)

        let task = Task { await store.prepareBatch(ids: store.queue.map(\.id)) }
        while !(await provider.availableStarted()) { await Task.yield() }
        store.cancelBatch()
        await task.value
        XCTAssertEqual(store.batchPhase, .cancelled)
        XCTAssertEqual(store.batchItems.map(\.state), [.cancelled])
    }
    func testStaleProviderErrorAfterCancellationCannotMutateNewBatchState() async {
        let provider = RecordingSigningProvider(
            failingNames: ["first.pdf"], delayedNames: ["first.pdf"])
        let store = makeStore(provider: provider)
        let url = makePDF(named: "first.pdf")
        await store.addDocuments(at: [url], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false

        await store.prepareBatch(ids: store.queue.map(\.id))
        let task = Task { await store.startBatch() }
        while await provider.signCount() < 1 { await Task.yield() }
        store.cancelBatch()
        await task.value

        XCTAssertEqual(store.batchPhase, .cancelled)
        XCTAssertEqual(store.batchItems.map(\.state), [.cancelled])
        XCTAssertEqual(store.queue.first?.status, .ready)
        XCTAssertNil(store.batchErrorDecisionRequest)
    }
    /// The switch, what the mark shows and its place: only together they draw something.
    private func placeMark(in store: SigningSessionStore, artwork: VisualMarkArtwork = .nameAndTime) {
        store.includeVisibleSignature = true
        store.visualMarkArtwork = artwork
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 0, pageRect: CGRect(x: 100, y: 100, width: 200, height: 70), rotationDegrees: 0)
    }

    /// The defect reported from the preview: a switch left on with no picture put a box with the
    /// name into the PDF, although the page showed nothing.
    func testTheSwitchWithoutAnythingChosenAddsNoMark() async throws {
        for format in [SigningOutputFormat.attachedASIC, .embeddedPAdES] {
            let provider = RecordingSigningProvider()
            let store = makeStore(provider: provider)
            let source = makePDF(named: "bez.pdf")
            await store.loadDocument(at: source)
            store.outputFormat = format
            store.includeQualifiedTimestamp = false
            store.includeVisibleSignature = true
            XCTAssertFalse(store.takesVisualMark)

            await store.sign()

            let recorded = await provider.recordedRequests()
            let request = try XCTUnwrap(recorded.first, store.lastError ?? "")
            XCTAssertNil(request.visualStamp)
            XCTAssertEqual(request.pdfData, try Data(contentsOf: source), "\(format)")
        }
    }

    func testTheMarkKeepsItsPlaceThroughBothPDFAConversions() throws {
        let document = try XCTUnwrap(PDFDocument(url: makePDF(named: "pdfa.pdf")))
        let page = try XCTUnwrap(document.page(at: 0))
        page.setBounds(CGRect(x: 56, y: 96, width: 500, height: 600), for: .cropBox)
        page.rotation = 90
        let rect = NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)

        let kept = try XCTUnwrap(document.dataRepresentation())
        XCTAssertEqual(SigningSessionStore.markRect(rect, on: document, page: 0, movedTo: kept), rect)

        let picture = try PDFAConverter.rasterizedPDFData(document: document)
        let moved = SigningSessionStore.markRect(rect, on: document, page: 0, movedTo: picture)
        // Displayed: 600 x 500 points of the crop box inside 792 x 612 of the media box.
        XCTAssertEqual(moved.x, (0.1 * 600 + 96) / 792, accuracy: 0.001)
        XCTAssertEqual(moved.y, (0.2 * 500 + 56) / 612, accuracy: 0.001)
        XCTAssertEqual(moved.width, 0.3 * 600 / 792, accuracy: 0.001)
        XCTAssertEqual(moved.height, 0.1 * 500 / 612, accuracy: 0.001)
    }

    private func makeNotedPDF(named name: String) throws -> URL {
        let url = makePDF(named: name)
        let document = try XCTUnwrap(PDFDocument(url: url))
        let note = PDFAnnotation(bounds: CGRect(x: 60, y: 60, width: 24, height: 24), forType: .text, withProperties: nil)
        note.contents = "Skrytý text"
        try XCTUnwrap(document.page(at: 0)).addAnnotation(note)
        try XCTUnwrap(document.dataRepresentation()).write(to: url)
        return url
    }

    func testBatchReportsHiddenNotesPerDocumentAndOffersItWithoutTheMark() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "cisty.pdf"), try makeNotedPDF(named: "poznamka.pdf")], selectLast: false)
        store.outputFormat = .attachedASIC
        store.includeQualifiedTimestamp = false
        placeMark(in: store)

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchItems.map(\.state), [.pending, .failed])
        XCTAssertEqual(store.batchItems[1].errorMessage, VisualMarkObstacle.comments.message)
        XCTAssertTrue(store.batchItems[1].stampUnavailable)
        store.signBatchItemWithoutVisualStamp(store.batchItems[1].id)
        XCTAssertEqual(store.batchItems[1].state, .pending)
        XCTAssertTrue(store.batchItems[1].stampOmitted)
        XCTAssertNil(store.batchOptionsError)
    }

    /// As PAdES the engine adds the mark without drawing the page again. Switching to ASiC-E
    /// afterwards has to be stopped too.
    func testSwitchingTheBatchToASiCNoticesHiddenNotes() async throws {
        let store = makeStore(provider: RecordingSigningProvider())
        await store.addDocuments(at: [makePDF(named: "cisty.pdf"), try makeNotedPDF(named: "poznamka.pdf")], selectLast: false)
        store.outputFormat = .embeddedPAdES
        placeMark(in: store)
        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchItems.map(\.state), [.pending, .pending])
        XCTAssertNil(store.batchOptionsError)

        store.outputFormat = .attachedASIC
        store.refreshReadyBatchOptions()
        XCTAssertEqual(store.batchItems.map(\.state), [.pending, .failed])
        XCTAssertEqual(store.batchItems[1].errorMessage, VisualMarkObstacle.comments.message)
        XCTAssertTrue(store.batchItems[1].stampUnavailable)

        // The message sends the person to PAdES, so PAdES must clear it.
        store.outputFormat = .embeddedPAdES
        store.refreshReadyBatchOptions()
        XCTAssertEqual(store.batchItems.map(\.state), [.pending, .pending])
        XCTAssertNil(store.batchItems[1].errorMessage)
        XCTAssertTrue(store.batchCanStart)
    }

    /// Nothing is signed yet when the mark fails in one document of a common container, so the
    /// person can still decide about that one.
    func testACommonContainerNamesTheDocumentThatCannotTakeTheMark() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "cisty.pdf"), try makeNotedPDF(named: "poznamka.pdf")], selectLast: false)
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .combined
        store.includeQualifiedTimestamp = false
        placeMark(in: store)
        store.signingPIN = "0000"
        await store.prepareBatch(ids: store.queue.map(\.id))
        // As if the check had not seen the note.
        store.batchItems[1].stampObstacle = nil
        store.refreshReadyBatchOptions()
        XCTAssertEqual(store.batchItems.map(\.state), [.pending, .pending])

        await store.startBatch()

        var count = await provider.signCount()
        XCTAssertEqual(count, 0)
        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchItems.map(\.state), [.pending, .failed])
        XCTAssertTrue(store.batchItems[1].stampUnavailable)
        XCTAssertEqual(store.lastError?.hasPrefix("poznamka.pdf: "), true)

        store.signBatchItemWithoutVisualStamp(store.batchItems[1].id)
        XCTAssertNil(store.lastError)
        await store.startBatch()
        count = await provider.signCount()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .signed])
        let pins = await provider.recordedRequests().map(\.pin)
        XCTAssertEqual(pins, ["0000"], "the second start still has the PIN of the ready batch")
    }

    /// Its bytes stay untouched, so in an ASiC-E the row says that the mark is missing.
    func testASignedPDFInAnASiCBatchSaysThatItGetsNoMark() async throws {
        let store = makeStore(provider: RecordingSigningProvider())
        await store.addDocuments(at: [makePDF(named: "cisty.pdf"), makeSignedPDF(named: "podpisane.pdf")], selectLast: false)
        store.outputFormat = .attachedASIC
        placeMark(in: store)
        await store.prepareBatch(ids: store.queue.map(\.id))
        let snapshot = try XCTUnwrap(store.batchSettingsSnapshot)
        XCTAssertNil(SigningSessionStore.batchStampPage(for: store.batchItems[1], snapshot: snapshot))
        XCTAssertEqual(store.batchItems[1].stampNote, "Bez vizuálneho podpisu, dokument je už podpísaný.")
        XCTAssertEqual(SigningSessionStore.batchStampPage(for: store.batchItems[0], snapshot: snapshot), 0)
    }

    /// A note with hidden text would be lost in an ASiC-E, so nothing reaches the card.
    func testHiddenNotesStopTheMarkBeforeTheCard() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let url = try makeNotedPDF(named: "poznamka.pdf")
        await store.loadDocument(at: url)
        store.outputFormat = .attachedASIC
        store.includeQualifiedTimestamp = false
        placeMark(in: store)

        await store.sign()

        var count = await provider.signCount()
        XCTAssertEqual(count, 0)
        XCTAssertEqual(store.lastError, VisualMarkObstacle.comments.message)
        XCTAssertNil(store.signedOutputURL)

        // Without the mark the same document is signed as it is.
        store.includeVisibleSignature = false
        await store.sign()
        count = await provider.signCount()
        XCTAssertEqual(count, 1)
        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first, store.lastError ?? "")
        XCTAssertEqual(request.pdfData, try Data(contentsOf: url))
    }

    // MARK: - Existing signatures and container layout

    func testCardDiscoveryUsesTheConfirmedPINAndCertificateDespiteLaterChanges() async throws {
        let placeholder = SigningIdentityInfo(id: "engine:secure_store", label: "Card",
                                              issuerSummary: "Test", requiresPIN: true)
        let chosen = SigningIdentityInfo(id: "engine-cert:123", label: "Chosen",
                                         issuerSummary: "Test", requiresPIN: true)
        let other = SigningIdentityInfo(id: "engine-cert:456", label: "Other",
                                        issuerSummary: "Test", requiresPIN: true)
        // The reader can show a placeholder while the previously chosen serial is still selected.
        let selections: [String?] = [chosen.id, placeholder.id, nil]
        for selection in selections {
            let provider = RecordingSigningProvider(availableIdentity: placeholder, resolvedIdentities: [other, chosen])
            let store = makeStore(provider: provider)
            await store.loadDocument(at: makePDF(named: "certificate.pdf"))
            store.selectedIdentityID = selection
            store.settingsStore.settings.signingPreferences.certificateID = selection == chosen.id ? other.id : chosen.id
            store.signingPIN = "1234"
            store.outputFormat = .embeddedPAdES
            placeMark(in: store)
            await provider.onResolve { [weak store] pin in
                XCTAssertEqual(pin, "1234")
                store?.signingPIN = "5678"
                store?.settingsStore.settings.signingPreferences.certificateID = other.id
                store?.chooseIdentity(other.id)
            }
            await provider.onSign { [weak store] in
                await store?.resolveCertificateForPreview(force: true)
            }

            await store.sign()

            XCTAssertNil(store.lastError)
            let requests = await provider.recordedRequests()
            let reads = await provider.resolveCount()
            XCTAssertEqual(reads, 1)
            XCTAssertEqual(requests.count, 1)
            let request = try XCTUnwrap(requests.first)
            XCTAssertEqual(request.identityID, chosen.id)
            XCTAssertEqual(request.pin, "1234")
            XCTAssertEqual(request.visualStamp?.certificateName, chosen.label)
            XCTAssertEqual(store.selectedIdentityID, chosen.id)
            XCTAssertEqual(store.signingPIN, "5678")
        }
    }

    func testMissingSelectedSerialStopsBeforeTheProviderSigns() async {
        let provider = RecordingSigningProvider(
            availableIdentity: SigningIdentityInfo(id: "engine:secure_store", label: "Card",
                                                   issuerSummary: "Test", requiresPIN: true),
            resolvedIdentities: [SigningIdentityInfo(id: "engine-cert:456", label: "Other",
                                                     issuerSummary: "Test", requiresPIN: true)])
        let store = makeStore(provider: provider)
        await store.loadDocument(at: makePDF(named: "missing.pdf"))
        store.selectedIdentityID = "engine-cert:123"
        store.signingPIN = "1234"
        placeMark(in: store)

        await store.sign()

        let count = await provider.signCount()
        XCTAssertEqual(count, 0)
        XCTAssertNil(store.selectedIdentityID)
        XCTAssertNotNil(store.lastError)
        XCTAssertNil(store.signedOutputURL)
    }

    /// A card that takes its PIN from the app, pressed "Podpísať KEP" with an empty field:
    /// the window asks for the PIN instead of failing with "Certifikát nie je dostupný",
    /// and nothing reaches the card until a PIN is entered.
    func testSigningWithoutAPINAsksForItInsteadOfFailing() async throws {
        let provider = RecordingSigningProvider(identityRequiresPIN: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false

        await store.sign()

        XCTAssertTrue(store.isAskingForSigningPIN)
        XCTAssertNil(store.lastError)
        XCTAssertFalse(store.isSigning)
        let none = await provider.recordedRequests()
        XCTAssertTrue(none.isEmpty)

        store.signingPIN = "1234"
        store.isAskingForSigningPIN = false
        await store.sign()

        let recorded = await provider.recordedRequests()
        XCTAssertEqual(recorded.first?.pin, "1234")
        XCTAssertFalse(store.isAskingForSigningPIN)
    }

    /// The engine builds the ASiC-E around the PDF itself; a container packaged by the
    /// app first ended up nested (`kontajner.asice`) inside the signed one.
    func testSingleASiCSigningHandsTheEngineThePDFUnderItsName() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(request.filename, "zmluva.pdf")
        XCTAssertTrue(request.signsExtraFilesAsDataObjects)
    }

    /// Single-document fail, retry, success through the real `sign()`, with the
    /// button phase derived at each rest state. Covers the visual idle, error,
    /// retry, error path at store level; only rendering needs the GUI.
    func testSingleSignFailureRetrySuccessDrivesButtonPhases() async throws {
        let provider = RecordingSigningProvider(
            failOnceNames: ["retry.pdf"], delayedNames: ["retry.pdf"])
        let store = makeStore(provider: provider)
        let source = makePDF(named: "retry.pdf")
        let original = try Data(contentsOf: source)
        await store.addDocuments(at: [source], selectLast: true)
        store.outputFormat = .attachedASIC
        store.convertToPDFA = true
        store.includeVisibleSignature = false
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false

        func phase() -> AsyncActionPhase {
            AsyncActionPhase.derive(
                isSigning: store.isSigning, lastError: store.lastError, canSign: store.canSign)
        }
        XCTAssertEqual(phase(), .idle)

        // First attempt fails while the button shows loading mid-flight.
        let first = Task { await store.sign() }
        var spins = 0
        while !store.isSigning, spins < 1_000 { await Task.yield(); spins += 1 }
        XCTAssertTrue(store.isSigning)
        XCTAssertEqual(phase(), .loading)
        await first.value
        XCTAssertEqual(store.step, .prepare)
        let message = try XCTUnwrap(store.lastError)
        XCTAssertEqual(phase(), .error(message))

        let attempted = await provider.recordedRequests()
        XCTAssertEqual(attempted.count, 1)
        let request = try XCTUnwrap(attempted.first)
        XCTAssertNotEqual(request.pdfData, original)
        XCTAssertTrue(PDFAValidator().validate(request.pdfData).isValid)
        XCTAssertEqual(request.extraFiles.first?.data, request.pdfData)
        XCTAssertTrue(store.pdfaPrepared)
        XCTAssertNil(store.signedOutputURL)
        XCTAssertNil(store.result)
        XCTAssertEqual(store.queue.first?.status, .failed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path),
                       ["retry.pdf"])

        // Only a second action can retry. The PDF/A choice remains in effect.
        await store.sign()
        XCTAssertEqual(store.step, .done)
        XCTAssertNil(store.lastError)
        let retried = await provider.recordedRequests()
        XCTAssertEqual(retried.count, 2)
        XCTAssertTrue(retried.allSatisfy { $0.pdfData != original })
    }

    func testCombinedASiCBatchSignsEveryPDFAsItsOwnDataObject() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .combined

        await store.prepareBatch(ids: store.queue.map(\.id))
        await store.startBatch()

        let requests = await provider.recordedRequests()
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertTrue(request.signsExtraFilesAsDataObjects)
        XCTAssertEqual(request.filename, "a.pdf")
        XCTAssertEqual(request.extraFiles.map(\.path), ["a.pdf", "b.pdf"])
        XCTAssertEqual(store.batchItems.compactMap(\.outputURL).count, 2)
        XCTAssertEqual(store.batchOutputs, store.batchItems.first?.outputURL.map { [$0] }, "one container is sent once")
    }

    func testPerDocumentASiCBatchWritesOneContainerPerDocument() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .perDocument

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchItems.compactMap(\.plannedOutputURL?.lastPathComponent),
                       ["a_podpisane.asice", "b_podpisane.asice"])
        await store.startBatch()

        let names = await provider.requestNames()
        XCTAssertEqual(names, ["a.pdf", "b.pdf"])
        XCTAssertEqual(store.batchItems.map(\.state), [.signed, .signed])
        let outputs = store.batchItems.compactMap(\.outputURL)
        XCTAssertEqual(outputs.map(\.lastPathComponent), ["a_podpisane.asice", "b_podpisane.asice"])
        XCTAssertTrue(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(store.batchOutputs, outputs)
    }

    func testBatchOutputsLeaveOutFailedDocuments() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        await provider.setFailingNames(["a.pdf"])

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchOutputs, [])
        let run = Task { await store.startBatch() }
        for _ in 0..<200 where store.batchErrorDecisionRequest == nil { try await Task.sleep(for: .milliseconds(20)) }
        store.decideBatchFailure(.continueBatch)
        await run.value

        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .signed])
        XCTAssertEqual(store.batchOutputs, [try XCTUnwrap(store.batchItems.last?.outputURL)])
    }

    func testCombinedASiCBatchUsesTheChosenContainerName() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let first = makePDF(named: "a.pdf")
        let second = first.deletingLastPathComponent().appendingPathComponent("b.pdf")
        try FileManager.default.copyItem(at: first, to: second)
        await store.addDocuments(at: [first, second], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .combined

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchContainerName, "a_podpisane")
        XCTAssertEqual(store.batchItems.compactMap(\.plannedOutputURL?.lastPathComponent),
                       ["a_podpisane.asice", "a_podpisane.asice"])

        store.batchContainerName = "Zmluvy/spolu.asice"
        store.refreshReadyBatchOptions()
        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertEqual(store.batchItems.compactMap(\.plannedOutputURL?.lastPathComponent),
                       ["Zmluvy-spolu.asice", "Zmluvy-spolu.asice"])

        store.batchContainerName = "   "
        store.refreshReadyBatchOptions()
        XCTAssertEqual(store.batchItems.first?.plannedOutputURL?.lastPathComponent, "a_podpisane.asice")

        store.batchContainerName = "Zmluvy spolu"
        store.refreshReadyBatchOptions()
        await store.startBatch()

        let requests = await provider.recordedRequests()
        XCTAssertEqual(requests.count, 1)
        let output = try XCTUnwrap(store.batchItems.first?.outputURL)
        XCTAssertEqual(output.lastPathComponent, "Zmluvy spolu.asice")
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
    }

    func testChangingBatchOptionsKeepsTheBatchReadyWithoutReadingTheCardAgain() async throws {
        let provider = RecordingSigningProvider(identityRequiresPIN: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC
        store.signingPIN = "1234"

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchPhase, .ready, store.lastError ?? "batch did not become ready")

        store.outputFormat = .embeddedPAdES
        store.includeQualifiedTimestamp = true
        store.convertToPDFA = true
        store.refreshReadyBatchOptions()

        XCTAssertEqual(store.batchPhase, .ready)
        let snapshot = try XCTUnwrap(store.batchSettingsSnapshot)
        XCTAssertEqual(snapshot.outputFormat, .embeddedPAdES)
        XCTAssertTrue(snapshot.includeQualifiedTimestamp)
        XCTAssertEqual(snapshot.tsaURL, TimestampAuthority.bosaURL)
        XCTAssertTrue(snapshot.convertToPDFA)
        XCTAssertEqual(snapshot.selectedIdentityID, "identity")
        XCTAssertEqual(store.batchItems.compactMap(\.plannedOutputURL?.lastPathComponent),
                       ["a_podpisane.pdf", "b_podpisane.pdf"])

        await store.startBatch()
        let resolveCount = await provider.resolveCount()
        XCTAssertEqual(resolveCount, 1)
        let formats = await provider.requestOutputFormats()
        XCTAssertEqual(formats, [.embeddedPAdES, .embeddedPAdES])
        let timestamps = await provider.requestTimestamps()
        XCTAssertEqual(timestamps, [true, true])
        let pins = await provider.requestPINs()
        XCTAssertEqual(pins, ["1234", "1234"])
    }

    func testInvalidTimestampServiceBlocksTheStartButKeepsTheBatchReady() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false

        await store.prepareBatch(ids: store.queue.map(\.id))
        let previousTSAURL = store.selectedTSAURL
        defer { store.selectedTSAURL = previousTSAURL }
        store.includeQualifiedTimestamp = true
        // Only a custom server can carry a malformed address; a selection outside the list
        // falls back to the default authority.
        store.addCustomTSA("bez schemy")
        store.refreshReadyBatchOptions()

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertNotNil(store.batchOptionsError)
        XCTAssertFalse(store.batchCanStart)
        await store.startBatch()
        let signCount = await provider.signCount()
        XCTAssertEqual(signCount, 0)

        store.includeQualifiedTimestamp = false
        store.refreshReadyBatchOptions()
        XCTAssertNil(store.batchOptionsError)
        XCTAssertTrue(store.batchCanStart)
    }

    /// Opening a signed PDF offers PAdES, so a further signature sits next to the first.
    func testSignedPDFPreselectsPAdESAndBlocksRewrites() async {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        store.outputFormat = .attachedASIC
        await store.addDocuments(at: [makeSignedPDF(named: "podpisane.pdf")], selectLast: true)

        XCTAssertEqual(store.sourceSignatureKind, .signedPDF)
        XCTAssertEqual(store.outputFormat, .embeddedPAdES)
        XCTAssertTrue(store.preservesSourceBytes)
        store.outputFormat = .attachedASIC
        XCTAssertTrue(store.bakedVisualStampIsBlocked)
        // The phone cannot draw a stamp without rewriting the signed PDF.
        store.outputFormat = .embeddedPAdES
        placeMark(in: store)
        XCTAssertFalse(store.canSignViaMobile)
    }

    /// The reported bug: a signed PDF signed as ASiC-E with a visual stamp and PDF/A was
    /// rewritten through PDFKit, which dropped its existing signature.
    func testSignedPDFReachesTheProviderWithItsOriginalBytes() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let source = makeSignedPDF(named: "podpisane.pdf")
        let original = try Data(contentsOf: source)
        await store.addDocuments(at: [source], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC
        store.includeVisibleSignature = true
        store.convertToPDFA = true

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first, store.lastError ?? "")
        XCTAssertNil(store.lastError)
        XCTAssertEqual(request.pdfData, original)
        XCTAssertNil(request.visualStamp)
    }

    /// A card PAdES signature on a signed PDF keeps the engine-drawn stamp: DSS adds it
    /// as an incremental update, so the bytes the app hands over stay the original ones.
    func testSignedPDFWithPAdESKeepsTheEngineStampAndOriginalBytes() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let source = makeSignedPDF(named: "podpisane.pdf")
        let original = try Data(contentsOf: source)
        await store.addDocuments(at: [source], selectLast: true)
        // A visual stamp needs the card's certificate already read.
        let certificate = SigningIdentityInfo(
            id: EngineBridgeSigningProvider.certificateIdentityPrefix + "1",
            label: "Test identity", issuerSummary: "Test issuer", requiresPIN: false)
        store.identities = [certificate]
        store.selectedIdentityID = certificate.id
        store.includeQualifiedTimestamp = false
        placeMark(in: store)

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first, store.lastError ?? "")
        XCTAssertEqual(request.outputFormat, .embeddedPAdES)
        XCTAssertEqual(request.pdfData, original)
        XCTAssertNotNil(request.visualStamp)
    }

    func testContainerIsHandedOverUnderItsOwnNameAsASiCE() async throws {
        let provider = RecordingSigningProvider(addsSignatureToExistingContainer: true)
        let store = makeStore(provider: provider)
        let source = try makeContainer(named: "zmluva.asice")
        let original = try Data(contentsOf: source)
        await store.addDocuments(at: [source], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        XCTAssertEqual(store.sourceSignatureKind, .asicContainer)
        XCTAssertFalse(store.canSignViaMobile)
        store.outputFormat = .embeddedPAdES

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(request.outputFormat, .attachedASIC)
        XCTAssertEqual(request.filename, "zmluva.asice")
        XCTAssertEqual(request.pdfData, original)
    }

    /// Without the engine a container would be wrapped in a new one, losing its signatures.
    func testContainerIsRefusedByAProviderThatCannotExtendIt() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [try makeContainer(named: "zmluva.asice")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false

        await store.sign()

        let signCount = await provider.signCount()
        XCTAssertEqual(signCount, 0)
        XCTAssertTrue(store.lastError?.contains(SigningSessionStore.containerNeedsEngineMessage) == true)
    }

    // MARK: - SAK authorization

    /// The register's clause joins the client's container in memory; the engine gets the
    /// repacked container, the client's file stays as it was, and the result is saved next to it.
    func testAuthorizationClauseIsSignedInsideTheClientsContainer() async throws {
        let provider = RecordingSigningProvider(addsSignatureToExistingContainer: true,
                                                containerSigner: { try Self.advocateSigned($0, covering: nil) })
        let store = makeStore(provider: provider)
        let source = try makeClientSignedContainer(named: "zmluva.asice")
        let original = try Data(contentsOf: source)
        await store.addDocuments(at: [source], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        XCTAssertEqual(store.signedPDFsInContainer().map(\.name), ["Zmluva o prevode.pdf"])
        let clientPDF = try XCTUnwrap(store.signedPDFsInContainer().first).data

        store.addAuthorizationClause(from: try makeClause(named: "Doložka autorizácie.pdf"))
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.authorizationClause?.fileName, "Doložka autorizácie.pdf")
        // Remembered choices must not reach the client's document or the clause.
        store.convertToPDFA = true
        store.includeVisibleSignature = true
        await store.sign()

        XCTAssertNil(store.lastError)
        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertEqual(request.outputFormat, .attachedASIC)
        XCTAssertTrue(request.includeTimestamp)
        let sent = Dictionary(try XCTUnwrap(ASiCEContainerVerifier.readEntries(request.pdfData)).map { ($0.name, $0.data) },
                              uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(sent["Zmluva o prevode.pdf"], clientPDF)
        XCTAssertEqual(sent["Doložka autorizácie.pdf"], Data("%PDF-1.7 doložka".utf8))
        XCTAssertEqual(try Data(contentsOf: source), original)
        let output = try XCTUnwrap(store.signedOutputURL)
        XCTAssertEqual(output.lastPathComponent, "zmluva_autorizovane.asice")
        XCTAssertEqual(output.deletingLastPathComponent().standardizedFileURL,
                       source.deletingLastPathComponent().standardizedFileURL)
    }

    /// A signature that leaves the clause out is no authorization: nothing is saved.
    func testAuthorizationIsNotSavedWhenTheNewSignatureMissesTheClause() async throws {
        let provider = RecordingSigningProvider(addsSignatureToExistingContainer: true,
                                                containerSigner: { try Self.advocateSigned($0, covering: ["Zmluva o prevode.pdf"]) })
        let store = makeStore(provider: provider)
        let source = try makeClientSignedContainer(named: "zmluva.asice")
        await store.addDocuments(at: [source], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.addAuthorizationClause(from: try makeClause(named: "Doložka.pdf"))

        await store.sign()

        XCTAssertEqual(store.lastError, AuthorizationContainer.Failure.notCovered("Doložka.pdf").errorDescription)
        XCTAssertNil(store.signedOutputURL)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
        XCTAssertFalse(siblings.contains { $0.contains("autorizovane") }, siblings.description)
    }

    func testAuthorizationWithANonQualifiedTimestampIsNotSaved() async throws {
        let provider = RecordingSigningProvider(addsSignatureToExistingContainer: true,
                                                containerSigner: { try Self.advocateSigned($0, covering: nil) },
                                                containerTimestampQualification: .notQualified)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [try makeClientSignedContainer(named: "zmluva.asice")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.addAuthorizationClause(from: try makeClause(named: "Doložka.pdf"))

        await store.sign()

        XCTAssertEqual(store.lastError, AuthorizationContainer.Failure.timestampNotQualified.errorDescription)
        XCTAssertNil(store.signedOutputURL)
    }

    func testAClauseIsRefusedForAContainerWithoutASignatureAndDroppedWithItsDocument() async throws {
        let provider = RecordingSigningProvider(addsSignatureToExistingContainer: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [try makeContainer(named: "nepodpisany.asice")], selectLast: true)
        store.addAuthorizationClause(from: try makeClause(named: "Doložka.pdf"))
        XCTAssertNil(store.authorizationClause)
        XCTAssertEqual(store.lastError, AuthorizationContainer.Failure.unsigned.errorDescription)

        await store.addDocuments(at: [try makeClientSignedContainer(named: "zmluva.asice")], selectLast: true)
        store.addAuthorizationClause(from: try makeClause(named: "Doložka.pdf"))
        XCTAssertNotNil(store.authorizationClause)
        await store.addDocuments(at: [makePDF(named: "iny.pdf")], selectLast: true)
        XCTAssertNil(store.authorizationClause)
    }

    private func makeClientSignedContainer(named name: String) throws -> URL {
        let pdfURL = makePDF(named: "Zmluva o prevode.pdf")
        let pdf = try Data(contentsOf: pdfURL)
        let entries = [
            ASiCEPackager.Entry(path: "mimetype", data: Data(ASiCEPackager.asicMimeType.utf8), storeUncompressed: true),
            ASiCEPackager.Entry(path: "Zmluva o prevode.pdf", data: pdf),
            ASiCEPackager.Entry(path: "META-INF/manifest.xml", data: Data(ASiCEPackager.manifestXML(
                entries: [(path: "Zmluva o prevode.pdf", mediaType: "application/pdf")]).utf8)),
            ASiCEPackager.Entry(path: "META-INF/signatures001.xml",
                                data: Self.signatureXML(covering: [("Zmluva o prevode.pdf", pdf)], timestamped: false)),
        ]
        let url = pdfURL.deletingLastPathComponent().appendingPathComponent(name)
        try ASiCEPackager().package(files: entries).write(to: url)
        return url
    }

    private func makeClause(named name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningBatchTests-\(UUID().uuidString)").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.7 doložka".utf8).write(to: url)
        return url
    }

    /// What the engine returns: the container with one more signature over the named documents,
    /// or over every document when `covering` is nil.
    nonisolated private static func advocateSigned(_ container: Data, covering names: [String]?) throws -> Data {
        let entries = try XCTUnwrap(ASiCEContainerVerifier.readEntries(container))
        let documents = entries.filter { $0.name != "mimetype" && !$0.name.hasPrefix("META-INF/") }
            .filter { names?.contains($0.name) ?? true }
        var files = entries.map { ASiCEPackager.Entry(path: $0.name, data: $0.data, storeUncompressed: $0.name == "mimetype") }
        files.append(ASiCEPackager.Entry(path: "META-INF/signatures002.xml",
                                         data: signatureXML(covering: documents.map { ($0.name, $0.data) }, timestamped: true)))
        return try ASiCEPackager().package(files: files)
    }

    nonisolated private static func signatureXML(covering documents: [(String, Data)], timestamped: Bool) -> Data {
        let references = documents.map { name, data in
            "<ds:Reference URI=\"\(name.replacingOccurrences(of: " ", with: "%20"))\"><ds:DigestValue>"
                + Data(SHA256.hash(data: data)).base64EncodedString() + "</ds:DigestValue></ds:Reference>"
        }.joined()
        return Data(("<asic:XAdESSignatures xmlns:asic=\"http://uri.etsi.org/02918/v1.2.1#\" "
            + "xmlns:ds=\"http://www.w3.org/2000/09/xmldsig#\"><ds:Signature><ds:SignedInfo>"
            + references + "</ds:SignedInfo>"
            + (timestamped ? "<ds:Object><xades:SignatureTimeStamp xmlns:xades=\"http://uri.etsi.org/01903/v1.3.2#\"/></ds:Object>" : "")
            + "</ds:Signature></asic:XAdESSignatures>").utf8)
    }

    func testFurtherSignatureOpensTheSignedOutputAsItsOwnDocument() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES
        await store.sign()
        let output = try XCTUnwrap(store.signedOutputURL)
        XCTAssertTrue(store.canAddFurtherSignature)

        await store.addFurtherSignature(to: output)

        XCTAssertEqual(store.queue.count, 2)
        XCTAssertEqual(store.sourceURL?.standardizedFileURL, output.standardizedFileURL)
        XCTAssertEqual(store.step, .prepare)
    }

    func testBatchRefusesAContainerAndSignsThePDF() async throws {
        let provider = RecordingSigningProvider(addsSignatureToExistingContainer: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [try makeContainer(named: "zmluva.asice"), makePDF(named: "clean.pdf")],
                                 selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))

        XCTAssertEqual(store.batchItems.map(\.state), [.failed, .pending])
        XCTAssertEqual(store.batchItems.first?.errorMessage, SigningSessionStore.containerInBatchMessage)
        await store.startBatch()
        let names = await provider.requestNames()
        XCTAssertEqual(names, ["clean.pdf"])
    }

    func testBatchKeepsASignedPDFsBytesDespitePDFAAndStamp() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        let signed = makeSignedPDF(named: "podpisane.pdf")
        let original = try Data(contentsOf: signed)
        await store.addDocuments(at: [signed, makePDF(named: "clean.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .combined
        store.convertToPDFA = true
        store.includeVisibleSignature = true
        store.visualMarkArtwork = .nameAndTime
        store.visualPlacement = VisibleSignaturePlacement(
            pageIndex: 0,
            pageRect: CGRect(x: 350, y: 100, width: 180, height: 70),
            rotationDegrees: 0)

        await store.prepareBatch(ids: store.queue.map(\.id))
        await store.startBatch()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        let entries = Dictionary(uniqueKeysWithValues: request.extraFiles.map { ($0.path, $0.data) })
        XCTAssertEqual(entries["podpisane.pdf"], original)
        XCTAssertNotEqual(entries["clean.pdf"], nil)
    }

    /// Card signing through the engine always carries a timestamp (the engine refuses
    /// Baseline B for ordinary files), so the switch being off must not leave the engine
    /// on its own fallback authority: the chosen one goes along, and the history says T.
    func testCardSigningThroughTheEngineSendsTheChosenAuthorityWithTheSwitchOff() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        let history = SignedDocumentStore(defaults: MemoryUserDefaults())
        store.signedDocumentStore = history
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.selectedTSAURL = "http://tsa.disig.sk/qts"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertNil(store.lastError)
        XCTAssertTrue(request.includeTimestamp)
        XCTAssertEqual(request.tsaURL, "http://tsa.disig.sk/qts")
        XCTAssertEqual(history.entries.first?.signatureLevel, "XAdES_BASELINE_T")
    }

    /// A provider that honours the switch still signs without a timestamp when it is off.
    func testAProviderThatHonoursTheSwitchSignsWithoutATimestamp() async throws {
        let provider = RecordingSigningProvider()
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertFalse(request.includeTimestamp)
        XCTAssertNil(request.tsaURL)
    }

    func testBatchThroughTheEngineSendsTheChosenAuthorityWithTheSwitchOff() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.selectedTSAURL = "http://tsa.disig.sk/qts"
        store.includeQualifiedTimestamp = false
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .combined

        await store.prepareBatch(ids: store.queue.map(\.id))
        await store.startBatch()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertTrue(request.includeTimestamp)
        XCTAssertEqual(request.tsaURL, "http://tsa.disig.sk/qts")
    }

    /// § 23 ods. 1 písm. b): with QTS the card signature also asks for a timestamp inside the
    /// signed data, from the same chosen authority.
    func testQTSBringsTheContentTimestampWithTheChosenAuthority() async throws {
        let provider = RecordingSigningProvider(addsContentTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "podanie.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.selectedTSAURL = "http://tsa.belgium.be/connect"
        store.outputFormat = .embeddedPAdES
        XCTAssertTrue(store.includeQualifiedTimestamp, "QTS is on by default")
        XCTAssertTrue(store.contentTimestampIsAvailable)
        XCTAssertEqual(store.qualifiedTimestampContentNote, SigningSessionStore.contentTimestampNote)

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertNil(store.lastError)
        XCTAssertTrue(request.includeContentTimestamp)
        XCTAssertTrue(request.includeTimestamp)
        XCTAssertEqual(request.tsaURL, "http://tsa.belgium.be/connect")
        XCTAssertTrue(store.lastSignatureContentTimestamped)
    }

    func testWithoutQTSNoContentTimestampIsAskedFor() async throws {
        let provider = RecordingSigningProvider(addsContentTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false
        XCTAssertNil(store.qualifiedTimestampContentNote)

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertFalse(request.includeContentTimestamp)
        XCTAssertFalse(request.includeTimestamp)
    }

    /// The phone services build their own signature: QTS on still lets the phone sign, with
    /// their timestamp only.
    func testThePhoneSignsWithQTSButWithoutAContentTimestamp() async throws {
        let provider = RecordingSigningProvider(addsContentTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "podanie.pdf")], selectLast: true)

        XCTAssertTrue(store.addsContentTimestamp(viaMobile: false))
        XCTAssertFalse(store.addsContentTimestamp(viaMobile: true))
    }

    func testAProviderWithoutContentTimestampsAddsNone() {
        let store = makeStore(provider: RecordingSigningProvider())

        XCTAssertFalse(store.contentTimestampIsAvailable)
        XCTAssertFalse(store.addsContentTimestamp(viaMobile: false))
        XCTAssertNil(store.qualifiedTimestampContentNote)
    }

    func testTheBatchCarriesTheContentTimestampWithQTS() async throws {
        let provider = RecordingSigningProvider(addsContentTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.selectedTSAURL = "http://tsa.belgium.be/connect"
        store.outputFormat = .attachedASIC

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchSettingsSnapshot?.includeContentTimestamp, true)
        await store.startBatch()

        let recorded = await provider.recordedRequests()
        XCTAssertEqual(recorded.count, 2)
        XCTAssertTrue(recorded.allSatisfy { $0.includeContentTimestamp && $0.includeTimestamp })
        // An ASiC-E never takes BOSA, whose timestamp slovensko.sk does not see in XAdES.
        XCTAssertTrue(recorded.allSatisfy { $0.tsaURL == TimestampAuthority.sectigoQualifiedURL })
    }

    func testTheBatchWithoutQTSAddsNoContentTimestamp() async throws {
        let provider = RecordingSigningProvider(addsContentTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.includeQualifiedTimestamp = false

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchSettingsSnapshot?.includeContentTimestamp, false)
    }

    /// A phone signature's stamp never names the Settings authority: the phone service
    /// picks its own. The card names the chosen one, and no timestamp means no name.
    func testTheStampNamesTheTimestampAuthorityOnlyForTheCard() {
        let store = makeStore(provider: RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true))
        XCTAssertEqual(store.stampTimestampAuthorityName(viaMobile: false, timestamped: true),
                       store.settings.activeTSA.name)
        XCTAssertEqual(store.stampTimestampAuthorityName(viaMobile: true, timestamped: true),
                       SigningSessionStore.mobileTimestampAuthorityLabel)
        XCTAssertNotEqual(SigningSessionStore.mobileTimestampAuthorityLabel, store.settings.activeTSA.name)
        XCTAssertNil(store.stampTimestampAuthorityName(viaMobile: true, timestamped: false))
        XCTAssertNil(store.stampTimestampAuthorityName(viaMobile: false, timestamped: false))
    }

    /// The user's own iPhone leads whenever it can take the document; the QR apps stay for the rest.
    func testOwnIPhoneIsPreferredOnlyForDocumentsItCanSign() async throws {
        let store = makeStore(provider: RecordingSigningProvider())
        XCTAssertNil(store.preferredMobileMethod(nearbyAvailable: true), "nothing is open")

        let url = try makePDF(named: "zmluva.pdf")
        await store.addDocuments(at: [url], selectLast: true)
        XCTAssertEqual(store.sourceByteCount, try Data(contentsOf: url).count)
        XCTAssertEqual(store.preferredMobileMethod(nearbyAvailable: true), .chevron7)
        XCTAssertNil(store.preferredMobileMethod(nearbyAvailable: false), "the build has no iPhone part")

        store.settingsStore.settings.mobileSigningEnabled = false
        XCTAssertNil(store.preferredMobileMethod(nearbyAvailable: true), "the person switched the phone off")
        store.settingsStore.settings.mobileSigningEnabled = true

        store.reset()
        XCTAssertEqual(store.sourceByteCount, 0)
        XCTAssertNil(store.preferredMobileMethod(nearbyAvailable: true))

        await store.addDocuments(at: [makeSignedPDF(named: "podpisane.pdf")], selectLast: true)
        XCTAssertEqual(store.sourceSignatureKind, .signedPDF)
        XCTAssertEqual(store.preferredMobileMethod(nearbyAvailable: true), .chevron7, "the iPhone adds a signature")
        // The stamp belongs to the card. It blocks the QR apps on a signed PDF, never the iPhone.
        placeMark(in: store)
        XCTAssertFalse(store.canSignViaMobile)
        XCTAssertTrue(store.canSignNearby)
        XCTAssertEqual(store.preferredMobileMethod(nearbyAvailable: true), .chevron7)
    }

    /// The switch is shown on and locked when only the card can sign; with the phone
    /// available it stays usable and says that the card adds the timestamp anyway.
    func testTheTimestampSwitchTellsTheTruthAboutCardSigning() {
        let engineStore = makeStore(provider: RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true))
        var settings = engineStore.settingsStore.settings
        settings.mobileSigningEnabled = false
        engineStore.settingsStore.settings = settings
        engineStore.includeQualifiedTimestamp = false
        XCTAssertTrue(engineStore.qualifiedTimestampIsLocked)
        XCTAssertTrue(engineStore.qualifiedTimestampSwitchIsOn)
        XCTAssertNotNil(engineStore.qualifiedTimestampNote)
        XCTAssertFalse(engineStore.qualifiedTimestampNote?.contains("\u{2014}") ?? true)

        settings.mobileSigningEnabled = true
        engineStore.settingsStore.settings = settings
        XCTAssertFalse(engineStore.qualifiedTimestampIsLocked)
        XCTAssertFalse(engineStore.qualifiedTimestampSwitchIsOn)
        XCTAssertNotNil(engineStore.qualifiedTimestampNote)
        engineStore.includeQualifiedTimestamp = true
        XCTAssertNil(engineStore.qualifiedTimestampNote)

        let honouringStore = makeStore(provider: RecordingSigningProvider())
        honouringStore.includeQualifiedTimestamp = false
        XCTAssertFalse(honouringStore.qualifiedTimestampIsLocked)
        XCTAssertFalse(honouringStore.qualifiedTimestampSwitchIsOn)
        XCTAssertNil(honouringStore.qualifiedTimestampNote)
    }

    /// A non-qualified authority left in the settings never reaches the engine under the
    /// "Kvalifikovaná časová pečiatka (QTS)" switch: the default qualified one goes instead.
    func testCardSigningNeverSendsARetiredUnqualifiedAuthority() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.selectedTSAURL = "http://timestamp.digicert.com"
        store.outputFormat = .attachedASIC

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertTrue(request.includeTimestamp)
        XCTAssertEqual(request.tsaURL, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertEqual(store.selectedTSAURL, TimestampAuthority.defaultURL)
        XCTAssertNil(store.timestampAuthorityWarning)
    }

    func testBatchNeverSendsARetiredUnqualifiedAuthority() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.selectedTSAURL = "http://timestamp.sectigo.com"
        store.outputFormat = .attachedASIC
        store.batchASiCPackaging = .combined

        await store.prepareBatch(ids: store.queue.map(\.id))
        await store.startBatch()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertEqual(request.tsaURL, TimestampAuthority.sectigoQualifiedURL)
    }

    /// slovensko.sk does not see a BOSA timestamp in XAdES (ECDSA), so an ASiC-E gets Sectigo
    /// with a note under the picker, while PAdES keeps BOSA.
    func testAnASiCEWithBOSAChosenTimestampsWithSectigo() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.outputFormat = .attachedASIC
        store.selectedTSAURL = TimestampAuthority.bosaURL
        let note = try XCTUnwrap(store.timestampAuthoritySubstitutionNote)
        XCTAssertFalse(note.contains("\u{2014}"))

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertEqual(request.tsaURL, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertEqual(store.lastTimestampAuthority?.url, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertEqual(store.selectedTSAURL, TimestampAuthority.bosaURL, "The choice itself stays")
    }

    func testASinglePAdESTimestampsWithTheDefaultSectigo() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.outputFormat = .embeddedPAdES
        XCTAssertNil(store.timestampAuthoritySubstitutionNote)

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertEqual(request.tsaURL, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertEqual(store.lastTimestampAuthority?.url, TimestampAuthority.sectigoQualifiedURL)
    }

    /// Another built-in or a custom authority is never overridden, also for an ASiC-E.
    func testAnASiCEKeepsAnAuthorityOtherThanBOSA() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.outputFormat = .attachedASIC
        store.selectedTSAURL = "http://tsa.disig.sk/qts"
        XCTAssertNil(store.timestampAuthoritySubstitutionNote)
        XCTAssertEqual(store.signatureTSAURL, "http://tsa.disig.sk/qts")
        store.addCustomTSA("https://tsa.kancelaria.test/tsp")
        XCTAssertEqual(store.signatureTSAURL, "https://tsa.kancelaria.test/tsp")
        XCTAssertNil(store.timestampAuthoritySubstitutionNote)
    }

    /// The batch picks the authority by the batch's format: ASiC-E Sectigo, PAdES BOSA.
    func testTheBatchPicksTheAuthorityByFormat() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchSettingsSnapshot?.tsaURL, TimestampAuthority.bosaURL)
        XCTAssertEqual(store.batchTimestampAuthorityNote, TimestampAuthority.batchSubstitutionNote)
        XCTAssertEqual(store.selectedTSAURL, TimestampAuthority.sectigoQualifiedURL, "The choice itself stays")
        store.outputFormat = .attachedASIC
        store.refreshReadyBatchOptions()
        XCTAssertEqual(store.batchTimestampAuthorityNote, TimestampAuthority.batchContainersNote)
        store.batchASiCPackaging = .combined
        XCTAssertNil(store.batchTimestampAuthorityNote, "One container takes one timestamp")
        store.batchASiCPackaging = .perDocument
        XCTAssertEqual(store.batchSettingsSnapshot?.tsaURL, TimestampAuthority.sectigoQualifiedURL)
        await store.startBatch()

        let recorded = await provider.recordedRequests()
        XCTAssertEqual(recorded.count, 2)
        XCTAssertTrue(recorded.allSatisfy { $0.tsaURL == TimestampAuthority.sectigoQualifiedURL })
    }

    /// Finder prepares a batch also for one file, which stays on the chosen Sectigo.
    func testABatchOfOnePDFKeepsSectigo() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "a.pdf")], selectLast: false)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.outputFormat = .embeddedPAdES

        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchSettingsSnapshot?.tsaURL, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertNil(store.batchTimestampAuthorityNote)
        store.refreshReadyBatchOptions()
        XCTAssertEqual(store.batchSettingsSnapshot?.tsaURL, TimestampAuthority.sectigoQualifiedURL)
    }

    /// A custom authority is still sent, but every picker warns that its qualification is unknown.
    func testACustomAuthorityIsSentWithAQualificationWarning() async throws {
        let provider = RecordingSigningProvider(alwaysAddsQualifiedTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        store.identities = await provider.availableIdentities()
        store.selectedIdentityID = "identity"
        store.addCustomTSA("https://tsa.kancelaria.test/tsp")
        store.outputFormat = .attachedASIC

        let warning = try XCTUnwrap(store.timestampAuthorityWarning)
        XCTAssertFalse(warning.contains("\u{2014}"))

        await store.sign()

        let recorded = await provider.recordedRequests()
        let request = try XCTUnwrap(recorded.first)
        XCTAssertEqual(request.tsaURL, "https://tsa.kancelaria.test/tsp")

        store.selectedTSAURL = "http://tsa.disig.sk/qts"
        XCTAssertNil(store.timestampAuthorityWarning)
    }

    /// Answers the check of a container when the test says so.
    @MainActor private final class ContainerRules {
        private var waiting: [CheckedContinuation<NearbyVerification.Refusal?, Never>] = []
        func check(_ container: Data) async -> NearbyVerification.Refusal? { await withCheckedContinuation { waiting.append($0) } }
        func answer(_ refusal: NearbyVerification.Refusal?) async {
            while waiting.isEmpty { await Task.yield() }
            waiting.removeFirst().resume(returning: refusal)
        }
    }

    func testAContainerGoesToTheIPhoneOnlyWhenTheIPhoneCouldSignIt() async throws {
        let rules = ContainerRules(), store = makeStore(provider: RecordingSigningProvider(addsSignatureToExistingContainer: true))
        store.checkContainer = rules.check
        let source = try makeClientSignedContainer(named: "zmluva.asice")
        await store.addDocuments(at: [source], selectLast: true)
        XCTAssertEqual(store.preferredMobileMethod(nearbyAvailable: true), .chevron7, "the button keeps its place and title")
        XCTAssertFalse(store.canSignNearby, "the check still runs")
        XCTAssertNil(store.nearbyRefusal)
        let checking = try XCTUnwrap(store.containerCheck)
        await rules.answer(nil)
        await checking.value
        XCTAssertTrue(store.canSignNearby)
        XCTAssertFalse(store.canSignRemotely, "a client gets only a PDF")
        XCTAssertFalse(store.canSignViaMobile)

        store.addAuthorizationClause(from: try makeClause(named: "Doložka.pdf"))
        XCTAssertFalse(store.canSignNearby)
        XCTAssertNil(store.preferredMobileMethod(nearbyAvailable: true))
        XCTAssertEqual(store.nearbyRefusal, "Cez iPhone sa podpísať nedá: doložku a podpis pridáte spolu iba kartou.")
        store.removeAuthorizationClause()
        XCTAssertTrue(store.canSignNearby)

        store.settingsStore.settings.mobileSigningEnabled = false
        XCTAssertFalse(store.canSignNearby)
        store.settingsStore.settings.mobileSigningEnabled = true

        for (refusal, text) in [
            (.mismatch, "Cez iPhone sa podpísať nedá: podpis v súbore nesedí s dokumentmi."),
            (.hidden, "Cez iPhone sa podpísať nedá: obsahuje súbor, ktorý iPhone nevie zobraziť. Súbor podpíšte kartou v čítačke."),
            (.other, "Cez iPhone sa podpísať nedá: tento súbor iPhone podpísať nevie. Súbor podpíšte kartou v čítačke."),
            (.unchecked, "Cez iPhone sa teraz podpísať nedá: súbor sa nepodarilo skontrolovať. Otvorte ho znova."),
        ] as [(NearbyVerification.Refusal, String)] {
            await store.selectQueueItem(try XCTUnwrap(store.selectedQueueID))
            let checking = try XCTUnwrap(store.containerCheck)
            await rules.answer(refusal)
            await checking.value
            XCTAssertFalse(store.canSignNearby)
            XCTAssertNil(store.preferredMobileMethod(nearbyAvailable: true))
            XCTAssertEqual(store.nearbyRefusal, text)
            store.settingsStore.settings.mobileSigningEnabled = false
            XCTAssertNil(store.nearbyRefusal, "nobody asked for the phone")
            store.settingsStore.settings.mobileSigningEnabled = true
        }
    }

    func testALateAnswerAboutAnotherContainerIsIgnored() async throws {
        let rules = ContainerRules(), store = makeStore(provider: RecordingSigningProvider(addsSignatureToExistingContainer: true))
        store.checkContainer = rules.check
        await store.addDocuments(at: [try makeClientSignedContainer(named: "prva.asice")], selectLast: true)
        let first = try XCTUnwrap(store.containerCheck)
        await store.addDocuments(at: [try makeClientSignedContainer(named: "druha.asice")], selectLast: true)
        let second = try XCTUnwrap(store.containerCheck)
        await rules.answer(nil)
        await first.value
        XCTAssertFalse(store.canSignNearby)
        await rules.answer(.mismatch)
        await second.value
        XCTAssertFalse(store.canSignNearby)
        XCTAssertNotNil(store.nearbyRefusal)

        await store.addDocuments(at: [try makeClientSignedContainer(named: "tretia.asice")], selectLast: true)
        let third = try XCTUnwrap(store.containerCheck)
        await store.addDocuments(at: [makePDF(named: "zmluva.pdf")], selectLast: true)
        await rules.answer(.other)
        await third.value
        XCTAssertNil(store.nearbyRefusal)
        XCTAssertTrue(store.canSignNearby)
        XCTAssertTrue(store.canSignRemotely)
    }

    /// A phone that returns fixed bytes, or fails.
    @MainActor private final class FixedPhone: PhoneSigning {
        let method = MobileSigningMethod.chevron7, isAvailable = true, advice = "", missedReceipt = false
        private(set) var started = false, cancelled = false, saved = false, releasedDocument = false
        private(set) var received: (name: String, bytes: Data)?
        func sign(name: String, pdf: Data) async throws -> SignedConversionResult {
            (started, releasedDocument, received) = (true, true, (name, pdf))
            return SignedConversionResult(pdfData: pdf, asicData: pdf + Data("signed".utf8), signedAt: Date(),
                                          signatureLabel: "iPhone", isLegallyBinding: true)
        }
        func didSave() { saved = true }
        func cancel() { cancelled = true }
    }

    func testAContainerFromTheIPhoneIsSavedBesideItsSource() async throws {
        let provider = RecordingSigningProvider(), store = makeStore(provider: provider) // This card could not extend a container.
        store.checkContainer = { _ in nil }
        store.outputFormat = .embeddedPAdES
        let source = try makeClientSignedContainer(named: "zmluva.sce"), original = try Data(contentsOf: source)
        await store.addDocuments(at: [source], selectLast: true)
        await store.containerCheck?.value
        store.includeVisibleSignature = true
        store.convertToPDFA = true
        let phone = FixedPhone()
        await store.sign(viaMobile: true, mobileMethod: .chevron7, phone: phone)

        XCTAssertNil(store.lastError)
        XCTAssertEqual(phone.received?.name, "zmluva.sce")
        XCTAssertEqual(phone.received?.bytes, original)
        XCTAssertTrue(phone.saved)
        let output = try XCTUnwrap(store.signedOutputURL)
        XCTAssertEqual(output.lastPathComponent, "zmluva_podpisane.asice")
        XCTAssertEqual(output.deletingLastPathComponent().standardizedFileURL, source.deletingLastPathComponent().standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: output), original + Data("signed".utf8))
        XCTAssertEqual(try Data(contentsOf: source), original)
        let signed = await provider.signCount()
        XCTAssertEqual(signed, 0)

        // The choice for the next PDF is still the person's own.
        await store.addDocuments(at: [makePDF(named: "dalsia.pdf")], selectLast: true)
        XCTAssertEqual(store.outputFormat, .embeddedPAdES)
    }

    func testARefusedContainerNeverReachesTheIPhone() async throws {
        let store = makeStore(provider: RecordingSigningProvider(addsSignatureToExistingContainer: true))
        store.checkContainer = { _ in .hidden }
        await store.addDocuments(at: [try makeClientSignedContainer(named: "zmluva.asice")], selectLast: true)
        await store.containerCheck?.value
        let phone = FixedPhone()
        await store.sign(viaMobile: true, mobileMethod: .chevron7, phone: phone)
        XCTAssertFalse(phone.started)
        XCTAssertNotNil(store.lastError)
        XCTAssertNil(store.signedOutputURL)
        // The QR apps still cannot add to a container.
        await store.sign(viaMobile: true, mobileMethod: .autogramMobile)
        XCTAssertNil(store.signedOutputURL)
    }

    func testNearbyResultFormatPreservesTheNextDocumentPreference() {
        let store = makeStore(provider: RecordingSigningProvider())
        store.outputFormat = .attachedASIC

        XCTAssertEqual(store.resultFormat(for: .chevron7), .embeddedPAdES)
        XCTAssertEqual(store.outputFormat, .attachedASIC)
        XCTAssertEqual(store.resultFormat(for: nil), .attachedASIC)
        XCTAssertEqual(store.resultFormat(for: .autogramMobile), .attachedASIC)
        XCTAssertEqual(store.resultFormat(for: .eidentita), .attachedASIC)
    }

    func testReopeningSignedItemNeverReusesDetailsOfAnotherSignature() async throws {
        let provider = RecordingSigningProvider(addsContentTimestamp: true)
        let store = makeStore(provider: provider)
        await store.addDocuments(at: [makePDF(named: "first.pdf"), makePDF(named: "second.pdf")],
                                 selectLast: false)
        XCTAssertEqual(store.queue.count, 2)
        for id in store.queue.map(\.id) {
            await store.selectQueueItem(id)
            store.identities = await provider.availableIdentities()
            store.selectedIdentityID = "identity"
            store.outputFormat = .embeddedPAdES
            store.selectedTSAURL = TimestampAuthority.bosaURL
            await store.sign()
            XCTAssertNil(store.lastError)
            XCTAssertNotNil(store.result)
            XCTAssertTrue(store.lastSignatureTimestamped)
            XCTAssertTrue(store.lastSignatureContentTimestamped)
            XCTAssertNotNil(store.lastTimestampAuthority)
        }

        let first = try XCTUnwrap(store.queue.first)
        let saved = try XCTUnwrap(first.signedOutputURL)
        await store.selectQueueItem(first.id)
        XCTAssertEqual(store.step, .done)
        XCTAssertEqual(store.signedOutputURL, saved)
        XCTAssertEqual(store.outputDirectory, saved.deletingLastPathComponent())
        XCTAssertNil(store.result)
        XCTAssertFalse(store.lastSignatureTimestamped)
        XCTAssertFalse(store.lastSignatureContentTimestamped)
        XCTAssertNil(store.lastTimestampAuthority)
        XCTAssertNil(store.lastTimestampQualification)
        XCTAssertNil(store.lastMobileSigningMethod)
    }

    private func makeStore(provider: RecordingSigningProvider) -> SigningSessionStore {
        let settings = makeSettingsStore()
        let recent = RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults())
        let store = SigningSessionStore(
            signingProvider: provider,
            settingsStore: settings,
            recentDocumentStore: recent)
        // Settings persist in the test process's defaults; start every test from the default.
        store.batchASiCPackaging = .perDocument
        store.selectedTSAURL = TimestampAuthority.defaultURL
        return store
    }


    /// A PDF with a signature dictionary marker, as `ExistingSignatureGuard` reads it.
    private func makeSignedPDF(named name: String) -> URL {
        let url = makePDF(named: name)
        var data = try! Data(contentsOf: url)
        data.append(Data("\n% /ByteRange [0 0 0 0]\n".utf8))
        try! data.write(to: url)
        return url
    }

    private func makeContainer(named name: String) throws -> URL {
        let pdfURL = makePDF(named: "vnutri.pdf")
        let entries = [
            ASiCEPackager.Entry(path: "mimetype", data: Data(ASiCEPackager.asicMimeType.utf8),
                                storeUncompressed: true),
            ASiCEPackager.Entry(path: "vnutri.pdf", data: try Data(contentsOf: pdfURL)),
            ASiCEPackager.Entry(path: "META-INF/manifest.xml", data: Data(ASiCEPackager.manifestXML(
                entries: [(path: "vnutri.pdf", mediaType: "application/pdf")]).utf8)),
        ]
        let url = pdfURL.deletingLastPathComponent().appendingPathComponent(name)
        try ASiCEPackager().package(files: entries).write(to: url)
        return url
    }

    private struct ShapedPage {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        var cropBox: CGRect?
        var rotation = 0
    }

    private func makeShapedPDF(named name: String, pages: [ShapedPage]) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningBatchTests-\(UUID().uuidString)")
            .appendingPathComponent(name)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let document = PDFDocument()
        for (index, spec) in pages.enumerated() {
            let page = PDFPage()
            page.setBounds(spec.mediaBox, for: .mediaBox)
            page.setBounds(spec.cropBox ?? spec.mediaBox, for: .cropBox)
            page.rotation = spec.rotation
            document.insert(page, at: index)
        }
        _ = document.write(to: url)
        return url
    }

    /// True when the rendered page has a pixel that is not white.
    private func hasInk(on page: PDFPage?) -> Bool {
        guard let page else { return false }
        let image = page.thumbnail(of: CGSize(width: 200, height: 260), for: .mediaBox)
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return false }
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                if color.alphaComponent > 0.1,
                   min(color.redComponent, color.greenComponent, color.blueComponent) < 0.9 {
                    return true
                }
            }
        }
        return false
    }

    private func makePDF(named name: String, pageCount: Int = 1) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningBatchTests-\(UUID().uuidString)")
            .appendingPathComponent(name)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let document = PDFDocument()
        for index in 0..<pageCount {
            let page = PDFPage()
            page.setBounds(pageBounds, for: .mediaBox)
            page.setBounds(pageBounds, for: .cropBox)
            document.insert(page, at: index)
        }
        _ = document.write(to: url)
        return url
    }


}

private actor RecordingSigningProvider: QualifiedSigningProviding {
    private var available: [SigningIdentityInfo]
    private var resolvedIdentities: [SigningIdentityInfo]
    private var inputInspectionByName: [String: InputSignatureInspectionResult]
    private var requests: [SigningRequest] = []
    private var failingNames: Set<String>
    private let unconfirmedOnceNames: Set<String>
    private let failOnceNames: Set<String>
    private let delayedNames: Set<String>
    private let availableDelayNanoseconds: UInt64
    private let identityAvailable: Bool
    private let returnsContainer: Bool
    private let embeddedPDF: Data?
    nonisolated let addsSignatureToExistingContainer: Bool
    private let containerSigner: (@Sendable (Data) throws -> Data)?
    private let containerTimestampQualification: TimestampQualification?
    nonisolated let alwaysAddsQualifiedTimestamp: Bool
    nonisolated let addsContentTimestamp: Bool
    private var attempts: [String: Int] = [:]
    private var resolveCalls = 0
    private var bulkInspectionCalls = 0
    private var didStartAvailable = false
    private var holdingReply = false

    func holdReply(_ hold: Bool) { holdingReply = hold }

    init(
        failingNames: Set<String> = [],
        unconfirmedOnceNames: Set<String> = [],
        failOnceNames: Set<String> = [],
        delayedNames: Set<String> = [],
        identityRequiresPIN: Bool = false,
        identityAvailable: Bool = true,
        returnsContainer: Bool = true,
        embeddedPDF: Data? = nil,
        availableDelayNanoseconds: UInt64 = 0,
        availableIdentity: SigningIdentityInfo? = nil,
        resolvedIdentities: [SigningIdentityInfo]? = nil,
        inputInspectionByName: [String: InputSignatureInspectionResult] = [:],
        addsSignatureToExistingContainer: Bool = false,
        alwaysAddsQualifiedTimestamp: Bool = false,
        addsContentTimestamp: Bool = false,
        containerSigner: (@Sendable (Data) throws -> Data)? = nil,
        containerTimestampQualification: TimestampQualification? = nil
    ) {
        self.containerTimestampQualification = containerTimestampQualification
        self.addsSignatureToExistingContainer = addsSignatureToExistingContainer
        self.containerSigner = containerSigner
        self.alwaysAddsQualifiedTimestamp = alwaysAddsQualifiedTimestamp
        self.addsContentTimestamp = addsContentTimestamp
        let identity = availableIdentity ?? SigningIdentityInfo(
            id: "identity", label: "Test identity", issuerSummary: "Test issuer",
            requiresPIN: identityRequiresPIN)
        available = [identity]
        self.resolvedIdentities = resolvedIdentities ?? [identity]
        self.inputInspectionByName = inputInspectionByName
        self.failingNames = failingNames
        self.unconfirmedOnceNames = unconfirmedOnceNames
        self.failOnceNames = failOnceNames
        self.delayedNames = delayedNames
        self.identityAvailable = identityAvailable
        self.returnsContainer = returnsContainer
        self.embeddedPDF = embeddedPDF
        self.availableDelayNanoseconds = availableDelayNanoseconds
    }

    func availableIdentities() async -> [SigningIdentityInfo] {
        didStartAvailable = true
        if availableDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: availableDelayNanoseconds)
        }
        return identityAvailable ? available : []
    }

    private var resolveAction: (@MainActor @Sendable (String) -> Void)?

    func onResolve(_ action: @escaping @MainActor @Sendable (String) -> Void) {
        resolveAction = action
    }

    func resolveIdentities(pin: String) async -> [SigningIdentityInfo]? {
        resolveCalls += 1
        await resolveAction?(pin)
        return resolvedIdentities
    }

    func inspectInputSignatures(in fileURL: URL) async -> InputSignatureInspectionResult {
        inputInspectionByName[fileURL.lastPathComponent]
            ?? .completed(signatures: [])
    }
    func inspectInputSignatures(in fileURLs: [URL]) async -> [URL: InputSignatureInspectionResult] {
        bulkInspectionCalls += 1
        return Dictionary(uniqueKeysWithValues: fileURLs.map { fileURL in
            (EnginePaths.canonical(fileURL),
             inputInspectionByName[fileURL.lastPathComponent]
                 ?? .completed(signatures: []))
        })
    }

    func bulkInspectionCount() -> Int {
        bulkInspectionCalls
    }


    private var signAction: (@MainActor @Sendable () async -> Void)?

    func onSign(_ action: @escaping @MainActor @Sendable () async -> Void) {
        signAction = action
    }

    func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        requests.append(request)
        if holdingReply {
            let deadline = ContinuousClock.now + .seconds(5)
            while holdingReply && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        }
        await signAction?()
        let name = request.extraFiles.first?.path ?? ""
        attempts[name, default: 0] += 1
        if delayedNames.contains(name) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if unconfirmedOnceNames.contains(name), attempts[name] == 1 {
            throw SigningError.signatureOutcomeUnknown
        }
        if failOnceNames.contains(name), attempts[name] == 1 {
            throw SigningError.signingFailed("SIGNING_FAILED")
        }
        if failingNames.contains(name) {
            throw SigningError.signingFailed("Test failure")
        }
        if let containerSigner, request.outputFormat == .attachedASIC {
            var result = SignedConversionResult(pdfData: request.pdfData, asicData: try containerSigner(request.pdfData),
                                                signedAt: Date(), signatureLabel: "Test signature", isLegallyBinding: false)
            result.timestampQualification = containerTimestampQualification
            return result
        }
        return SignedConversionResult(
            pdfData: request.outputFormat == .embeddedPAdES ? (embeddedPDF ?? request.pdfData) : request.pdfData,
            asicData: returnsContainer && request.outputFormat == .attachedASIC
                ? Data([0x50, 0x4B, 0x03, 0x04]) : nil,
            signedAt: Date(),
            signatureLabel: "Test signature",
            isLegallyBinding: false)
    }
    func recordedRequests() -> [SigningRequest] {
        requests
    }
    func requestOutputFormats() -> [SigningOutputFormat] {
        requests.map(\.outputFormat)
    }
    func requestTimestamps() -> [Bool] {
        requests.map(\.includeTimestamp)
    }

    func setFailingNames(_ names: Set<String>) {
        failingNames = names
    }

    func signCount() -> Int {
        requests.count
    }

    func resolveCount() -> Int {
        resolveCalls
    }

    func requestPINs() -> [String?] {
        requests.map(\.pin)
    }
    func requestNames() -> [String] {
        requests.compactMap { $0.extraFiles.first?.path }
    }


    func requestVisualStamps() -> [VisualStampSpec?] {
        requests.map(\.visualStamp)
    }

    func requestVisualStampPresence() -> [Bool] {
        requests.map { $0.visualStamp != nil }
    }

    func availableStarted() -> Bool {
        didStartAvailable
    }
}

/// Stands in for `EIDKeyboardHandoff`, which needs a running app, and counts its handoffs.
@MainActor
private final class CountingHandoff: MiddlewareInputHandoff {
    private(set) var begins = 0

    var onBegin: (() -> Void)?

    func begin() {
        begins += 1
        onBegin?()
    }
    func end() {}
}
