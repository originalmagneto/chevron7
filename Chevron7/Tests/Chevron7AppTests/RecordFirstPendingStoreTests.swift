// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7TestSupport
import Foundation
import Observation
import XCTest
@testable import Chevron7App
@testable import Chevron7Kit

@MainActor
final class RecordFirstPendingStoreTests: XCTestCase {
    static func samplePending(id: UUID = UUID(), signedAt: Date = Date(),
                              stage: RecordFirstPending.Stage = .awaitingEZZK,
                              number: String = "1563-261119-1") -> RecordFirstPending {
        var attestation = AttestationData(performingPerson: .empty)
        attestation.originalDocumentName = "Zmluva o dielo"
        attestation.evidenceNumber = number
        return RecordFirstPending(
            recordID: id, stage: stage, recordSignedAt: signedAt,
            direction: .paperToElectronic, originalFingerprints: nil,
            mode: .test, evidenceNumber: number, conversionTime: signedAt,
            finalPDF: Data("%PDF-1.7 final".utf8), fingerprint: "ab",
            containerDocumentName: "Zmluva o dielo.pdf",
            containerFiles: [ASiCEPackager.Entry(path: "1563.xml.xdcf", data: Data("<xdc/>".utf8))],
            directory: URL(fileURLWithPath: "/tmp/out", isDirectory: true),
            stampsSignatures: true, timestampServers: ["https://tsa.example"], tsaURL: nil,
            attestation: attestation, clientOutput: .singlePDF,
            appendedClause: AppendedClause(pages: Data("%PDF pages".utf8), attachment: Data("<xdc/>".utf8),
                                           attachmentName: "1563.xml.xdcf"),
            fixedTarget: URL(fileURLWithPath: "/tmp/out/Zmluva o dielo.pdf"),
            clientTimestampServers: ["https://bosa.example"], clientTSAURL: nil)
    }

    func testSavedPendingSurvivesReload() throws {
        let directory = makeTemporaryDirectory("pending-store")
        let pending = Self.samplePending()
        try RecordFirstPendingStore(directory: directory).save(pending)

        let reloaded = RecordFirstPendingStore(directory: directory)

        XCTAssertEqual(reloaded.pending(id: pending.recordID), pending)
        XCTAssertEqual(reloaded.all.count, 1)
    }

    /// A conversion stored by an earlier version may name BOSA for the client signature.
    func testAStoredConversionAsksSectigoWhateverAuthorityItNames() throws {
        let directory = makeTemporaryDirectory("pending-store-tsa")
        let pending = Self.samplePending()
        XCTAssertEqual(pending.clientTimestampServers, ["https://bosa.example"])
        try RecordFirstPendingStore(directory: directory).save(pending)

        let reloaded = try XCTUnwrap(RecordFirstPendingStore(directory: directory).pending(id: pending.recordID))

        XCTAssertEqual(reloaded.clientTimestampURL, TimestampAuthority.sectigoQualifiedURL)
    }

    func testReloadIgnoresDeliveredRowsAfterFailedCleanupButKeepsUnsignedClientOutputs() throws {
        let root = makeTemporaryDirectory("pending-cleanup")
        let directory = RecordFirstPendingStore.directory(inStorageRoot: root)
        let register = LocalEvidenceStore(directory: root)
        let store = RecordFirstPendingStore(directory: directory, evidenceStore: register)
        let delivered = Self.samplePending(stage: .signingClientContainer)
        let unfinished = Self.samplePending(stage: .signingClientContainer, number: "1563-261119-2")
        for pending in [delivered, unfinished] {
            try store.save(pending)
            let row = EvidenceRecord(
                id: pending.recordID, status: .processed, direction: pending.direction,
                originalName: "Original", newDocumentName: pending.containerDocumentName,
                evidenceNumber: pending.evidenceNumber, fingerprintSHA256Hex: pending.fingerprint,
                attestationXML: "<x/>", conversionTime: pending.conversionTime, performingPersonName: "Test",
                securityElementCount: 0, totalPages: 1, totalSheets: 1, pdfFileName: pending.containerDocumentName,
                deliveredFileName: pending.recordID == delivered.recordID ? "signed.pdf" : nil, ezzkMode: pending.mode)
            XCTAssertTrue(register.upsert(row))
        }
        let file = directory.appendingPathComponent("\(delivered.recordID.uuidString).plist")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        XCTAssertFalse(store.remove(id: delivered.recordID))

        let reloaded = RecordFirstPendingStore(directory: directory, evidenceStore: LocalEvidenceStore(directory: root))
        XCTAssertEqual(reloaded.all.map(\.recordID), [unfinished.recordID])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        reloaded.reload()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(reloaded.pending(id: unfinished.recordID), unfinished)
    }

    func testRemoveDeletesFile() throws {
        let directory = makeTemporaryDirectory("pending-store-remove")
        let store = RecordFirstPendingStore(directory: directory)
        let pending = Self.samplePending()
        try store.save(pending)

        store.remove(id: pending.recordID)

        XCTAssertNil(store.pending(id: pending.recordID))
        XCTAssertTrue(RecordFirstPendingStore(directory: directory).all.isEmpty)
    }

    func testUndecodableFileIsSkipped() throws {
        let directory = makeTemporaryDirectory("pending-store-garbage")
        let garbage = directory.appendingPathComponent("\(UUID().uuidString).plist")
        try Data("not a plist".utf8).write(to: garbage)

        let store = RecordFirstPendingStore(directory: directory)

        XCTAssertTrue(store.all.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: garbage.path), "never deleted")
    }

    func testAllIsSortedBySignedTime() throws {
        let store = RecordFirstPendingStore(directory: makeTemporaryDirectory("pending-store-order"))
        let later = Self.samplePending(signedAt: Date(timeIntervalSince1970: 2_000))
        let earlier = Self.samplePending(signedAt: Date(timeIntervalSince1970: 1_000))
        try store.save(later)
        try store.save(earlier)

        XCTAssertEqual(store.all.map(\.recordID), [earlier.recordID, later.recordID])
    }

    func testLookupTracksReorderingRemovalAndReload() throws {
        let directory = makeTemporaryDirectory("pending-store-positions")
        let store = RecordFirstPendingStore(directory: directory)
        let first = Self.samplePending(signedAt: Date(timeIntervalSince1970: 100))
        let second = Self.samplePending(signedAt: Date(timeIntervalSince1970: 200))
        try store.save(first)
        try store.save(second)
        XCTAssertEqual(store.pending(id: first.recordID), first)
        let replacement = Self.samplePending(id: first.recordID, signedAt: Date(timeIntervalSince1970: 300),
                                             stage: .signingClientContainer)
        try store.save(replacement)
        XCTAssertEqual(store.pending(id: first.recordID), replacement)
        XCTAssertEqual(store.pending(id: second.recordID), second)
        store.remove(id: second.recordID)
        XCTAssertNil(store.pending(id: second.recordID))
        XCTAssertEqual(store.pending(id: first.recordID), replacement)

        try RecordFirstPendingStore(directory: directory).save(second)
        store.reload()
        XCTAssertEqual(store.pending(id: second.recordID), second)
        XCTAssertEqual(store.pending(id: first.recordID), replacement)
    }

    func testDuplicateFilesKeepTheEarliestMatch() throws {
        let directory = makeTemporaryDirectory("pending-store-duplicate")
        let first = Self.samplePending(signedAt: Date(timeIntervalSince1970: 100))
        let second = Self.samplePending(id: first.recordID, signedAt: Date(timeIntervalSince1970: 200))
        try RecordFirstPendingStore(directory: directory).save(second)
        try PropertyListEncoder().encode(first).write(to: directory.appending(path: "copy.plist"))
        let store = RecordFirstPendingStore(directory: directory)
        XCTAssertEqual(store.all, [first, second])
        XCTAssertEqual(store.pending(id: first.recordID), first)
    }

    func testCachedHitsAndMissesObserveChanges() async throws {
        let store = RecordFirstPendingStore(directory: makeTemporaryDirectory("pending-store-observation"))
        let pending = Self.samplePending()
        XCTAssertNil(store.pending(id: pending.recordID))
        let added = expectation(description: "New pending conversion observed")
        withObservationTracking {
            XCTAssertNil(store.pending(id: pending.recordID))
        } onChange: {
            added.fulfill()
        }
        try store.save(pending)
        XCTAssertEqual(store.pending(id: pending.recordID), pending)
        let removed = expectation(description: "Removed pending conversion observed")
        withObservationTracking {
            XCTAssertEqual(store.pending(id: pending.recordID), pending)
        } onChange: {
            removed.fulfill()
        }
        store.remove(id: pending.recordID)
        await fulfillment(of: [added, removed], timeout: 2)
        XCTAssertNil(store.pending(id: pending.recordID))
    }

    func testFailedWriteKeepsThePendingInMemory() throws {
        let file = makeTemporaryDirectory("pending-store-blocked").appendingPathComponent("blocker")
        try Data().write(to: file)
        // A file where the folder should be: the write fails.
        let store = RecordFirstPendingStore(directory: file)
        let pending = Self.samplePending()

        XCTAssertNil(store.pending(id: pending.recordID))
        XCTAssertThrowsError(try store.save(pending))
        XCTAssertEqual(store.pending(id: pending.recordID), pending)
    }
}
