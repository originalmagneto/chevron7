// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7TestSupport
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import Chevron7App
@testable import Chevron7Kit

/// ZaKo under the order of 1. 1. 2027 (`ZakoRegime.recordFirst`): the record 1.2 is signed and
/// sent first, the clause and the PDF/A are signed only after EZZK has processed the record.
/// Demo with the test preview stands in for the date; nothing leaves the machine.
@MainActor
final class ZakoRecordFirstFlowTests: XCTestCase {
    func testRecordIsSignedAndProcessedBeforeTheClientContainer() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        let demoService = try XCTUnwrap(settingsStore.ezzkService as? MockEZZKService)
        var clientSignedAfterProcessed: Bool?
        provider.onClientSigning = {
            clientSignedAfterProcessed = settingsStore.evidenceStore.record(id: store.currentRecordID)?.status == .processed
        }

        await store.authorizeAndSign()

        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.step, .done)
        XCTAssertEqual(provider.kinds, [.record, .client], "the record is signed first")
        XCTAssertEqual(clientSignedAfterProcessed, true, "the clause is signed only once EZZK processed the record")
        XCTAssertNil(store.recordFirstPending)
        let row = try XCTUnwrap(settingsStore.evidenceStore.record(id: store.currentRecordID))
        XCTAssertEqual(row.status, .processed)
        XCTAssertEqual(row.clientOutput, .asicContainer, "a new row names its output")
        XCTAssertNil(row.revisionOneLength)
        XCTAssertEqual(row.formPack?.recordVersion, "1.2")
        XCTAssertEqual(row.formPack?.packID, FormPackRepository.record12Unverified.id)
        XCTAssertTrue(row.attestationXML.contains(OfficialForm.record_1_2.namespace))
        XCTAssertLessThan(row.conversionTime, ZakoRegime.recordFirstFrom,
                          "the preview keeps the real conversion time")
        XCTAssertEqual(demoService.submittedRecords.count, 1)
        let outputs = try FileManager.default.contentsOfDirectory(atPath: try XCTUnwrap(store.outputDirectory).path)
        XCTAssertEqual(outputs.count, 1, "outputs: \(outputs)")
        XCTAssertEqual(row.deliveredFileName, outputs.first)
        XCTAssertEqual(row.pdfFileName, "Zmluva o dielo.pdf")
        XCTAssertFalse(settingsStore.recordFirstPendingStore.hasDelivery(id: row.id))
        let number = try XCTUnwrap(store.attestation.evidenceNumber)
        XCTAssertNil(settingsStore.evidenceNumberPool.reusable(mode: .demo, at: Date(), excluding: []),
                     "the number \(number) is spent")
    }

    func testOverlappingSessionsCannotBothSignThePendingOutput() async throws {
        try requireXMLLint()
        for separateStore in [false, true] {
            let settings = makeSettingsStore()
            let provider = OrderRecordingProvider()
            settings.useRealSigningProvider(provider)
            let first = try makeReadyStore(settingsStore: settings)
            let id = first.currentRecordID
            let directory = makeTemporaryDirectory("concurrent-client-signature")
            first.outputDirectoryOverride = directory
            var attempted = false
            provider.duringClientSigning = {
                guard !attempted else { return }
                attempted = true
                let other = separateStore ? self.makeRestartedSettingsStore(from: settings) : settings
                other.useRealSigningProvider(provider)
                let second = ZakoSessionStore(settingsStore: other,
                    exampleBank: ExampleBank(directory: self.makeTemporaryDirectory("pending-bank")))
                XCTAssertEqual(second.openPendingConversion(id: id), .opened)
                second.identities = first.identities
                second.selectedIdentityID = first.selectedIdentityID
                await second.authorizeAndSign()
                XCTAssertEqual(second.lastError, EZZKStatusChecker.rowBusyMessage)
                XCTAssertEqual(second.recordFirstPending?.stage, .signingClientContainer)
                XCTAssertTrue(settings.statusChecker.isBusy(id))
                if separateStore { XCTAssertFalse(other.statusChecker.isBusy(id)) }
            }

            await first.authorizeAndSign()
            provider.duringClientSigning = nil

            XCTAssertTrue(attempted)
            XCTAssertNil(first.lastError)
            XCTAssertFalse(settings.statusChecker.isBusy(id))
            XCTAssertEqual(provider.kinds, [.record, .client])
            let name = try XCTUnwrap(settings.evidenceStore.record(id: id)?.deliveredFileName)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [name])
        }
    }

    func testCancelledClientSignatureReleasesTheHoldForExplicitRetry() async throws {
        try requireXMLLint()
        let settings = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settings.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settings)
        let id = store.currentRecordID
        // An empty lock file can survive a force quit, but its process lock cannot.
        let lock = settings.storageRoot.appendingPathComponent("Evidence/.client-signature-\(id.uuidString).lock")
        try Data().write(to: lock)
        provider.duringClientSigning = { throw CancellationError() }

        await store.authorizeAndSign()

        XCTAssertEqual(store.recordFirstPending?.stage, .signingClientContainer)
        XCTAssertFalse(settings.statusChecker.isBusy(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lock.path))
        XCTAssertNil(settings.evidenceStore.record(id: id)?.deliveredFileName)
        provider.duringClientSigning = nil
        await store.authorizeAndSign()

        XCTAssertEqual(provider.kinds, [.record, .client, .client])
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.step, .done)
        XCTAssertFalse(settings.statusChecker.isBusy(id))
        XCTAssertNotNil(settings.evidenceStore.record(id: id)?.deliveredFileName)
    }

    func testFailedPendingCleanupWarnsWithoutOfferingTheDeliveredFileForSigningAgain() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        let file = settingsStore.recordFirstPendingStore.directory
            .appendingPathComponent("\(store.currentRecordID.uuidString).plist")
        provider.onClientSigning = {
            do {
                try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
            } catch {
                XCTFail(error.localizedDescription)
            }
        }
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }

        await store.authorizeAndSign()

        XCTAssertEqual(store.step, .done)
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(provider.kinds, [.record, .client])
        let target = try XCTUnwrap(store.deliveredFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let restarted = makeRestartedSettingsStore(from: settingsStore)
        XCTAssertNil(restarted.recordFirstPendingStore.pending(id: store.currentRecordID))
        XCTAssertEqual(restarted.evidenceStore.record(id: store.currentRecordID)?.deliveredFileName, target.lastPathComponent)
        // The register was committed but the app could not remove either pending file.
        XCTAssertTrue(restarted.recordFirstPendingStore.hasDelivery(id: store.currentRecordID))
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        let original = try Data(contentsOf: target)
        try FileManager.default.removeItem(at: target)
        let missing = makeRestartedSettingsStore(from: restarted)
        XCTAssertNotNil(missing.recordFirstPendingStore.pending(id: store.currentRecordID))
        XCTAssertTrue(missing.recordFirstPendingStore.hasDelivery(id: store.currentRecordID))
        try original.write(to: target)
        let secondRestart = makeRestartedSettingsStore(from: restarted)
        XCTAssertNil(secondRestart.recordFirstPendingStore.pending(id: store.currentRecordID))
        XCTAssertFalse(secondRestart.recordFirstPendingStore.hasDelivery(id: store.currentRecordID))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(provider.kinds, [.record, .client])
    }

    func testFailedDeliveryWriteShowsErrorAndKeepsOutputWithoutOfferingAnotherSignature() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        let directory = makeTemporaryDirectory("delivery-conflict")
        store.outputDirectoryOverride = directory
        provider.onClientSigning = {
            self.replaceRegister(in: settingsStore)
        }

        await store.authorizeAndSign()

        XCTAssertEqual(provider.kinds, [.record, .client])
        XCTAssertEqual(store.step, .done)
        XCTAssertNotNil(store.result)
        XCTAssertEqual(store.outputDirectory, directory)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files.count, 1)
        let file = try XCTUnwrap(files.first)
        XCTAssertEqual(store.deliveredFile, directory.appendingPathComponent(file))
        XCTAssertTrue(try XCTUnwrap(store.lastError).contains(file))
        XCTAssertEqual(store.submissionStatus, .processed)
        XCTAssertNil(store.recordFirstPending)
        let id = store.currentRecordID
        XCTAssertTrue(settingsStore.recordFirstPendingStore.hasDelivery(id: id))
        XCTAssertNotNil(settingsStore.recordFirstPendingStore.pending(id: id))
        let row = try XCTUnwrap(LocalEvidenceStore(directory: settingsStore.storageRoot).record(id: id))
        XCTAssertEqual(row.status, .processed)
        XCTAssertNil(row.deliveredFileName)

        // The on-disk state is identical to a crash after the no-replace move, before
        // committing the register. A different app instance must not need a new signature.
        let original = try Data(contentsOf: directory.appendingPathComponent(file))
        let restarted = makeRestartedSettingsStore(from: settingsStore)
        let session = try reopenDelivery(id: id, settings: restarted, provider: provider)
        XCTAssertNil(restarted.evidenceStore.record(id: id)?.deliveredFileName, "opening is not confirmation")
        await session.authorizeAndSign()
        XCTAssertNil(session.lastError)
        XCTAssertEqual(session.step, .done)
        XCTAssertEqual(session.deliveredFile, directory.appendingPathComponent(file))
        XCTAssertEqual(provider.kinds, [.record, .client])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [file])
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(file)), original)
        let final = makeRestartedSettingsStore(from: restarted)
        XCTAssertEqual(final.evidenceStore.record(id: id)?.deliveredFileName, file)
        XCTAssertNil(final.recordFirstPendingStore.pending(id: id))
        XCTAssertFalse(final.recordFirstPendingStore.hasDelivery(id: id))
        store.resetSession(keepingProfile: true)
        XCTAssertNil(store.deliveredFile)
    }

    func testUncertainDeliveryNeverReSignsOrOverwritesAChangedRowOrFile() async throws {
        try requireXMLLint()
        for change in ["bytes", "missing", "link", "receipt", "number", "status", "name", "pdf", "time", "fallback", "deleted"] {
            let settings = makeSettingsStore()
            let provider = OrderRecordingProvider()
            settings.useRealSigningProvider(provider)
            let store = try makeReadyStore(settingsStore: settings)
            let id = store.currentRecordID
            let directory = makeTemporaryDirectory("delivery-uncertain")
            store.outputDirectoryOverride = directory
            provider.onClientSigning = { self.replaceRegister(in: settings) }
            await store.authorizeAndSign()
            let target = try XCTUnwrap(store.deliveredFile)
            let external = LocalEvidenceStore(directory: settings.storageRoot)
            var row = try XCTUnwrap(external.record(id: id))
            XCTAssertNil(row.deliveredFileName)
            switch change {
            case "bytes":
                var bytes = try Data(contentsOf: target)
                bytes[0] ^= 1
                try bytes.write(to: target)
            case "missing":
                try FileManager.default.removeItem(at: target)
            case "link":
                let backup = makeTemporaryDirectory("original-delivery").appendingPathComponent("copy")
                try FileManager.default.moveItem(at: target, to: backup)
                try FileManager.default.createSymbolicLink(at: target, withDestinationURL: backup)
            case "receipt":
                let receipt = settings.recordFirstPendingStore.directory.appendingPathComponent("\(id.uuidString).delivery")
                try Data("corrupt".utf8).write(to: receipt)
            case "deleted":
                XCTAssertTrue(external.delete(id: id))
            default:
                if change == "number" { row.evidenceNumber = "other" }
                if change == "status" { row.status = .rejected }
                if change == "name" { row.deliveredFileName = "another.asice" }
                if change == "pdf" { row.pdfFileName = "another.pdf" }
                if change == "time" { row.updatedAt.addTimeInterval(30) }
                if change == "fallback" { row.deliveredToFallbackFolder = true }
                XCTAssertTrue(external.upsert(row))
            }
            let register = settings.storageRoot.appendingPathComponent("Evidence/register.json")
            let before = try Data(contentsOf: register)
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            let restarted = makeRestartedSettingsStore(from: settings)
            let watcher = RecordFirstWatcher(settingsStore: restarted, isBusy: { _ in false }, notifier: RecordingNotifier())
            await watcher.runOnce()
            let session = try reopenDelivery(id: id, settings: restarted, provider: provider)
            await session.authorizeAndSign()
            XCTAssertEqual(session.lastError, ZakoSessionStore.recordFirstDeliveryUncertainMessage, change)
            XCTAssertEqual(provider.kinds, [.record, .client], change)
            XCTAssertEqual(try Data(contentsOf: register), before, change)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), files, change)
            let final = makeRestartedSettingsStore(from: restarted)
            XCTAssertNotNil(final.recordFirstPendingStore.pending(id: id), change)
            XCTAssertTrue(final.recordFirstPendingStore.hasDelivery(id: id), change)
        }
    }

    private func reopenDelivery(id: UUID, settings: AppSettingsStore,
                                provider: OrderRecordingProvider) throws -> ZakoSessionStore {
        settings.useRealSigningProvider(provider)
        let session = ZakoSessionStore(settingsStore: settings,
            exampleBank: ExampleBank(directory: makeTemporaryDirectory("delivery-bank")))
        XCTAssertEqual(session.openPendingConversion(id: id), .opened)
        session.identities = [SigningIdentityInfo(id: "demo", label: "Test", issuerSummary: "Test",
                                                  isMandateCertificate: true, isQualified: true)]
        session.selectedIdentityID = "demo"
        return session
    }

    func testFailedFirstWriteStopsBeforeSecondSignatureOrSubmissionInBothOrders() async throws {
        try requireXMLLint()
        for recordFirst in [false, true] {
            let settingsStore = makeSettingsStore()
            let provider = OrderRecordingProvider()
            settingsStore.useRealSigningProvider(provider)
            let store = try makeReadyStore(settingsStore: settingsStore, preview: recordFirst)
            let demo = try XCTUnwrap(settingsStore.ezzkService as? MockEZZKService)
            let conflict = { @MainActor in self.replaceRegister(in: settingsStore) }
            if recordFirst { provider.onRecordSigning = conflict } else { provider.onClientSigning = conflict }

            await store.authorizeAndSign()

            XCTAssertTrue(demo.submittedRecords.isEmpty)
            XCTAssertTrue(settingsStore.evidenceStore.records.isEmpty)
            XCTAssertFalse(settingsStore.statusChecker.isBusy(store.currentRecordID))
            XCTAssertNil(store.recordFirstPending)
            let error = try XCTUnwrap(store.lastError)
            XCTAssertTrue(error.contains(try XCTUnwrap(settingsStore.evidenceStore.loadError)))
            if recordFirst {
                XCTAssertEqual(provider.kinds, [.record])
                XCTAssertNil(store.outputDirectory)
                XCTAssertNotEqual(store.step, .done)
                let path = "Evidence/records/\(store.currentRecordID.uuidString).asice"
                XCTAssertTrue(error.contains(path))
                XCTAssertTrue(FileManager.default.fileExists(atPath: settingsStore.storageRoot.appendingPathComponent(path).path))
                XCTAssertNil(settingsStore.evidenceNumberPool.reusable(mode: .demo, at: Date(), excluding: []))
            } else {
                XCTAssertEqual(provider.kinds, [.client])
                XCTAssertEqual(store.step, .done)
                XCTAssertNotNil(store.result)
                let directory = try XCTUnwrap(store.outputDirectory)
                let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                XCTAssertEqual(files.count, 1)
                let file = try XCTUnwrap(files.first)
                XCTAssertEqual(store.deliveredFile, directory.appendingPathComponent(file))
                XCTAssertTrue(error.contains(file))
            }
        }
    }

    /// Simulate a competing atomic write during a suspended signature without changing any row.
    private func replaceRegister(in store: AppSettingsStore) {
        let url = store.storageRoot.appendingPathComponent("Evidence/register.json")
        XCTAssertNoThrow(try JSONEncoder.pretty.encode(store.evidenceStore.records).write(to: url, options: .atomic))
    }

    func testWithoutPreviewTodayTheClauseIsSignedFirst() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore, preview: false)

        await store.authorizeAndSign()

        XCTAssertEqual(store.step, .done, store.lastError ?? "")
        XCTAssertEqual(provider.kinds, [.client, .record])
        let row = try XCTUnwrap(settingsStore.evidenceStore.record(id: store.currentRecordID))
        XCTAssertEqual(row.formPack?.recordVersion, "1.0")
    }

    func testRejectedRecordStopsTheConversionBeforeTheClient() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        store.recordFirstLookup = { id in
            guard var row = settingsStore.evidenceStore.record(id: id) else { return .refused("") }
            row.status = .rejected
            row.ezzkResultCode = 12
            row.ezzkResultDescription = "Neznámy obsah"
            row.updatedAt = Date()
            settingsStore.evidenceStore.upsert(row)
            return .row(row)
        }

        await store.authorizeAndSign()

        XCTAssertEqual(provider.kinds, [.record])
        XCTAssertNotEqual(store.step, .done)
        XCTAssertNil(store.recordFirstPending)
        XCTAssertEqual(store.lastError, ZakoSessionStore.recordFirstRejectedMessage(code: 12, description: "Neznámy obsah"))
        XCTAssertTrue(settingsStore.recordFirstPendingStore.all.isEmpty, "the stored conversion is removed too")
        let directory = store.outputDirectory
        XCTAssertNil(directory, "nothing is delivered")
        XCTAssertNil(store.attestation.evidenceNumber, "the next attempt takes a new number")
        XCTAssertNil(settingsStore.evidenceStore.record(id: store.currentRecordID), "and writes a new row")
        XCTAssertEqual(settingsStore.evidenceStore.records.first?.status, .rejected, "the refused row stays as it is")
        XCTAssertEqual(settingsStore.evidenceStore.records.count, 1)
    }

    func testFailedImmediateVerificationWriteKeepsTheConversionAndExplainsThePause() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        let demo = try XCTUnwrap(settingsStore.ezzkService as? MockEZZKService)
        let notifier = RecordingNotifier()
        store.recordFirstNotifier = notifier
        store.recordFirstLookup = { id in
            let lock = open(settingsStore.storageRoot.appendingPathComponent("Evidence").path,
                            O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
            XCTAssertGreaterThanOrEqual(lock, 0)
            defer { if lock >= 0 { close(lock) } }
            return await settingsStore.statusChecker.verify(id: id)
        }

        await store.authorizeAndSign()

        let failure = try XCTUnwrap(settingsStore.evidenceStore.loadError)
        XCTAssertEqual(store.lastError, failure)
        XCTAssertFalse(store.awaitsEZZKInBackground)
        XCTAssertEqual(notifier.authorizationRequests, 0)
        XCTAssertEqual(provider.kinds, [.record])
        XCTAssertEqual(demo.submittedRecords.count, 1)
        XCTAssertNil(store.outputDirectory)
        XCTAssertEqual(store.recordFirstPending?.stage, .awaitingEZZK)
        let reopened = makeRestartedSettingsStore(from: settingsStore)
        XCTAssertEqual(reopened.evidenceStore.record(id: store.currentRecordID)?.status, .acceptedForProcessing)
        XCTAssertEqual(reopened.recordFirstPendingStore.pending(id: store.currentRecordID)?.stage, .awaitingEZZK)
    }

    func testUnprocessedRecordGoesToTheBackground() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        let notifier = RecordingNotifier()
        store.recordFirstNotifier = notifier
        store.recordFirstLookup = { id in .row(try! XCTUnwrap(settingsStore.evidenceStore.record(id: id))) }

        await store.authorizeAndSign()

        XCTAssertNil(store.lastError)
        XCTAssertEqual(provider.kinds, [.record], "nothing is signed for the client yet")
        XCTAssertEqual(store.step, .done)
        XCTAssertTrue(store.awaitsEZZKInBackground)
        XCTAssertFalse(store.isAuthorizing, "the advocate can go on at once")
        XCTAssertEqual(notifier.authorizationRequests, 1)
        let onDisk = RecordFirstPendingStore(directory: settingsStore.recordFirstPendingStore.directory)
        XCTAssertEqual(onDisk.pending(id: store.currentRecordID)?.stage, .awaitingEZZK)
        XCTAssertEqual(settingsStore.evidenceStore.record(id: store.currentRecordID)?.status, .acceptedForProcessing)

        // A new document leaves it to the background.
        store.resetSession(keepingProfile: true)
        XCTAssertNil(store.recordFirstPending)
        XCTAssertNotNil(settingsStore.recordFirstPendingStore.pending(id: onDisk.all[0].recordID))
    }

    /// Processed in the background, the conversion is finished after a restart from the stored
    /// files: no second record, number or send.
    func testLoadedPendingFinishesAfterRestartWithoutSecondRecord() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        let demoService = try XCTUnwrap(settingsStore.ezzkService as? MockEZZKService)
        store.recordFirstLookup = { id in .row(try! XCTUnwrap(settingsStore.evidenceStore.record(id: id))) }
        await store.authorizeAndSign()
        let id = store.currentRecordID
        let number = try XCTUnwrap(store.attestation.evidenceNumber)

        // The watcher sees EZZK's processing and readies the clause.
        let notifier = RecordingNotifier()
        let watcher = RecordFirstWatcher(settingsStore: settingsStore, isBusy: { _ in false }, notifier: notifier)
        var row = try XCTUnwrap(settingsStore.evidenceStore.record(id: id))
        row.status = .processed
        settingsStore.evidenceStore.upsert(row)
        await watcher.runOnce()
        XCTAssertEqual(notifier.processed, [id])

        // Restart: a new app on the same storage.
        let restarted = makeRestartedSettingsStore(from: settingsStore)
        restarted.useRealSigningProvider(provider)
        let zako = ZakoSessionStore(settingsStore: restarted,
                                    exampleBank: ExampleBank(directory: makeTemporaryDirectory("record-first-restart-bank")))
        XCTAssertEqual(zako.openPendingConversion(id: id), .opened)
        XCTAssertEqual(zako.step, .authorize)
        XCTAssertTrue(zako.isLoadedPendingConversion)
        zako.identities = [SigningIdentityInfo(id: "demo", label: "Test mandátny certifikát",
                                               issuerSummary: "Test CA", isMandateCertificate: true,
                                               isQualified: true)]
        zako.selectedIdentityID = "demo"
        XCTAssertTrue(zako.canBeginAuthorization)

        await zako.authorizeAndSign()

        XCTAssertEqual(zako.step, .done, zako.lastError ?? "")
        XCTAssertEqual(provider.kinds, [.record, .client], "the record is never signed twice")
        XCTAssertEqual(zako.attestation.evidenceNumber, number)
        XCTAssertEqual(demoService.submittedRecords.count, 1, "the record is sent once")
        XCTAssertNil(restarted.recordFirstPendingStore.pending(id: id))
        XCTAssertTrue(RecordFirstPendingStore(directory: restarted.recordFirstPendingStore.directory).all.isEmpty)
        XCTAssertNotNil(restarted.evidenceStore.record(id: id)?.deliveredFileName)

        // The earlier app instance still has its own pending snapshot.
        XCTAssertEqual(store.openPendingConversion(id: id), .opened)
        await store.authorizeAndSign()
        XCTAssertEqual(store.lastError, try XCTUnwrap(settingsStore.evidenceStore.loadError))
        XCTAssertEqual(provider.kinds, [.record, .client])
    }

    func testOpenPendingAsksBeforeDiscardingWork() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        settingsStore.useRealSigningProvider(OrderRecordingProvider())
        let store = try makeReadyStore(settingsStore: settingsStore)
        store.recordFirstLookup = { id in .row(try! XCTUnwrap(settingsStore.evidenceStore.record(id: id))) }
        await store.authorizeAndSign()
        let id = store.currentRecordID
        store.resetSession(keepingProfile: true)
        store.step = .attestation

        XCTAssertEqual(store.openPendingConversion(id: id), .needsDiscardConfirmation)
        XCTAssertEqual(store.step, .attestation, "nothing is thrown away without confirmation")
        XCTAssertEqual(store.openPendingConversion(id: id, discardingCurrentWork: true), .opened)
        XCTAssertEqual(store.step, .authorize)
        XCTAssertEqual(store.openPendingConversion(id: UUID()), .missing)
    }

    func testOpenPendingRefusedWhileAuthorizing() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        settingsStore.useRealSigningProvider(OrderRecordingProvider())
        let store = try makeReadyStore(settingsStore: settingsStore)
        store.recordFirstLookup = { id in .row(try! XCTUnwrap(settingsStore.evidenceStore.record(id: id))) }
        await store.authorizeAndSign()
        let id = store.currentRecordID
        store.isAuthorizing = true
        defer { store.isAuthorizing = false }

        XCTAssertEqual(store.openPendingConversion(id: id), .busy)
    }

    /// A record-first conversion waiting for EZZK never reaches the authorize notice, so every
    /// message there reads as a failure.
    func testAuthorizeNoticeReadsAsFailure() {
        let failure = AuthorizeNoticePresentation(message: "Karta odmietla PIN.")
        XCTAssertEqual(failure.title, "Konverziu sa nepodarilo autorizovať")
        XCTAssertEqual(failure.message, "Karta odmietla PIN.")
        XCTAssertEqual(failure.tone, .failure)
    }

    func testFailedRecordSignatureLeavesNoRowAndKeepsTheNumber() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        provider.refusesRecord = true
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)

        await store.authorizeAndSign()

        XCTAssertEqual(provider.kinds, [.record])
        XCTAssertNotNil(store.lastError)
        XCTAssertTrue(settingsStore.evidenceStore.records.isEmpty, "no row before the record is signed")
        XCTAssertNil(store.recordFirstPending)
        // Demo keeps no pool; the number stays on the conversion (outside Demo the pool keeps
        // it, because only a signed record or client container removes it).
        let number = try XCTUnwrap(store.attestation.evidenceNumber)

        provider.refusesRecord = false
        await store.authorizeAndSign()

        XCTAssertEqual(store.step, .done, store.lastError ?? "")
        XCTAssertEqual(store.attestation.evidenceNumber, number, "the next attempt uses the same number")
        XCTAssertEqual(provider.kinds, [.record, .record, .client])
        XCTAssertEqual(settingsStore.evidenceStore.records.count, 1)
    }

    /// Outside Demo the pool keeps an allocated number until a signed record carries it.
    func testOutsideDemoFailedRecordSignatureKeepsTheNumberInThePool() async throws {
        try requireXMLLint()
        let transport = ScriptedTransport([Self.optionsReply])
        let controller = EZZKAccountController(mode: .test, credentialStore: MemoryCredentialStore(),
                                               transportFactory: { _ in transport }, productionPolicy: .refused)
        let settingsStore = makeSettingsStore(ezzkAccountController: controller)
        let provider = OrderRecordingProvider()
        provider.refusesRecord = true
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        let allocatedAt = Date()
        settingsStore.evidenceNumberPool.add(.init(number: "1563-261016-7", mode: .test, allocatedAt: allocatedAt))
        store.attestation.evidenceNumber = "1563-261016-7"
        store.attestation.evidenceNumberAllocatedAt = allocatedAt
        store.attestation.evidenceNumberMode = .test

        await store.authorizeAndSign()

        XCTAssertEqual(provider.kinds, [.record])
        XCTAssertTrue(settingsStore.evidenceStore.records.isEmpty)
        XCTAssertEqual(settingsStore.evidenceNumberPool.reusable(mode: .test, at: allocatedAt, excluding: [])?.number,
                       "1563-261016-7")
        XCTAssertEqual(transport.operations, ["GetOptions"], "nothing but the server time reaches EZZK")
    }

    func testPhoneIsRefusedUnderTheNewOrder() async throws {
        let settingsStore = makeSettingsStore()
        settingsStore.settings.mobileSigningEnabled = true
        let store = try makeReadyStore(settingsStore: settingsStore)

        await store.authorizeAndSign(viaMobile: true)

        XCTAssertEqual(store.lastError, ZakoSessionStore.recordFirstMobileMessage)
        XCTAssertNil(store.attestation.evidenceNumber, "no number for a conversion that cannot run")
    }

    func testChangedFormRefusesToResume() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        store.recordFirstLookup = { id in .row(try! XCTUnwrap(settingsStore.evidenceStore.record(id: id))) }
        await store.authorizeAndSign()
        XCTAssertNotNil(store.recordFirstPending)

        store.attestation.originalDocumentName = "Iný názov"
        await store.authorizeAndSign()

        XCTAssertEqual(store.lastError, ZakoSessionStore.recordFirstFormChangedMessage)
        XCTAssertEqual(provider.kinds, [.record])
    }

    /// E→E: the record names the original's documents in order, so a resume after they changed
    /// (here the order of two files) refuses and signs nothing.
    func testE2EPendingRefusesAfterOriginalChange() async throws {
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        store.direction = .electronicToElectronic
        let a = Data(SHA256.hash(data: Data("a".utf8)))
        let b = Data(SHA256.hash(data: Data("b".utf8)))
        store.electronicOriginal = try Self.electronicOriginal(fingerprints: [b, a])
        store.attachRecordFirstPending(Self.e2ePending(attestation: store.attestation, fingerprints: [a, b]))

        await store.resumeRecordFirst(viaMobile: false)

        XCTAssertEqual(store.lastError, ZakoSessionStore.recordFirstOriginalChangedMessage)
        XCTAssertEqual(store.lastError, "Pôvodný dokument alebo poradie jeho súborov sa od podpisu záznamu zmenili. Dokončite konverziu s pôvodným stavom alebo začnite novú.")
        XCTAssertTrue(provider.kinds.isEmpty, "nothing is signed")
        XCTAssertNotNil(store.recordFirstPending, "the conversion can still be finished with the original state")

        // The same documents in the signed order pass this check (and stop later, at the missing row).
        store.lastError = nil
        store.electronicOriginal = try Self.electronicOriginal(fingerprints: [a, b])
        await store.resumeRecordFirst(viaMobile: false)
        XCTAssertEqual(store.lastError, ZakoSessionStore.recordFirstMissingRowMessage)
        XCTAssertTrue(provider.kinds.isEmpty)
    }

    /// An E→E original whose documents carry `fingerprints`, in that order.
    private static func electronicOriginal(fingerprints: [Data]) throws -> ElectronicOriginal {
        let pdf = Data("%PDF-1.7\n".utf8) + Data(repeating: 0x41, count: 200)
        var signature = E2EEvidenceFixtures.Signature()
        signature.signedRevisionLength = pdf.count
        let evidence = try ConversionEvidence.decode(payloadJSON: E2EEvidenceFixtures.payload(signatures: [signature]))
        var original = try ElectronicOriginal.make(sourceName: "zmluva.pdf", sourceData: pdf, evidence: evidence)
        let template = try XCTUnwrap(original.documents.first)
        original.documents = fingerprints.enumerated().map { index, fingerprint in
            var document = template
            document.name = "zmluva-\(index + 1)"
            document.sha256 = fingerprint
            return document
        }
        return original
    }

    private static func e2ePending(attestation: AttestationData, fingerprints: [Data]) -> RecordFirstPending {
        RecordFirstPending(
            recordID: UUID(), stage: .awaitingEZZK,
            direction: .electronicToElectronic, originalFingerprints: fingerprints,
            mode: .demo, evidenceNumber: "1563-261118-1", conversionTime: Date(),
            finalPDF: Data("%PDF-1.7\n".utf8), fingerprint: "00", containerDocumentName: "zmluva.pdf",
            containerFiles: [], directory: FileManager.default.temporaryDirectory,
            stampsSignatures: false, timestampServers: nil, tsaURL: nil, attestation: attestation,
            clientOutput: .asicContainer, appendedClause: nil, fixedTarget: nil,
            clientTimestampServers: nil, clientTSAURL: nil)
    }

    // MARK: - One PDF (AppSettings.ZakoClientOutput.singlePDF)

    /// The PDF/A check of the appended clause runs before the record is signed, so a result that
    /// would not be PDF/A-3b costs no signature, no row and no number.
    func testRecordFirstChecksPdfaBeforeRecord() async throws {
        try requireXMLLint()
        let (settingsStore, transport) = makeTestModeSettingsStore()
        let provider = SinglePDFRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore, output: .singlePDF)
        let renderer = StubClausePageRenderer()
        store.clausePageRenderer = renderer
        let check = CheckRecorder(status: 3, stderr: "6.8-1 embedded file\n")
        store.pdfClauseCheckRunner = check.runner
        let directory = makeTemporaryDirectory("record-first-single-pdf-check")
        store.outputDirectoryOverride = directory
        let number = seedNumber(store: store, settingsStore: settingsStore)
        // Should the check be skipped, the wait ends at once instead of after 30 minutes.
        store.recordFirstLookup = { id in .row(try! XCTUnwrap(settingsStore.evidenceStore.record(id: id))) }

        await store.authorizeAndSign()

        XCTAssertEqual(store.lastError,
                       PdfClauseCheckRunner.Failure.notCompliant(["6.8-1 embedded file"]).errorDescription)
        XCTAssertEqual(check.calls, 1)
        XCTAssertEqual(renderer.renderedXML.count, 1)
        XCTAssertTrue(provider.requests.isEmpty, "no record is signed")
        XCTAssertTrue(settingsStore.evidenceStore.records.isEmpty, "no row")
        XCTAssertNil(store.recordFirstPending)
        XCTAssertEqual(settingsStore.evidenceNumberPool.reusable(mode: .test, at: Date(), excluding: [])?.number, number)
        XCTAssertEqual(transport.operations, ["GetOptions"], "nothing but the server time reaches EZZK")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    /// The rules behind a refused PDF/A-3b check go to the ZaKo log without the temporary paths.
    func testPDFACheckFailureIsLoggedWithoutPaths() {
        let logged = ZakoSessionStore.logPDFACheckFailure([
            "6.8-1 embedded file",
            "6.2.11.4.1-1 font not embedded in /private/var/folders/x1/T/pdf-clause-check-1/source.pdf"
        ])
        XCTAssertEqual(logged, ["6.8-1 embedded file", "6.2.11.4.1-1 font not embedded in <cesta>"])
    }

    func testRecordFirstSinglePDFRequestShape() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = SinglePDFRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore, output: .singlePDF)
        let renderer = StubClausePageRenderer()
        store.clausePageRenderer = renderer
        let check = CheckRecorder(status: 0, stderr: "", provider: provider)
        store.pdfClauseCheckRunner = check.runner
        let directory = makeTemporaryDirectory("record-first-single-pdf-shape")
        store.outputDirectoryOverride = directory

        await store.authorizeAndSign()

        XCTAssertEqual(store.step, .done, store.lastError ?? "")
        XCTAssertEqual(provider.requests.map(\.signsAsRecordContainer), [true, false], "the record is signed first")
        XCTAssertEqual(check.requestsBeforeCheck, [0], "the PDF/A check runs before the record is signed")
        let request = try XCTUnwrap(provider.clientRequests.first)
        XCTAssertEqual(request.outputFormat, .embeddedPAdES)
        XCTAssertEqual(request.filename, "Zmluva o dielo.pdf")
        XCTAssertTrue(request.extraFiles.isEmpty)
        XCTAssertFalse(request.signsExtraFilesAsDataObjects)
        let clause = try XCTUnwrap(request.appendedClause)
        let renderedXML = try XCTUnwrap(renderer.renderedXML.first)
        XCTAssertEqual(renderer.renderedForms, [.clause_1_3])
        XCTAssertEqual(clause.pages, StubClausePageRenderer.pages)
        XCTAssertEqual(clause.attachment, XMLDataContainerBuilder.build(formXML: renderedXML, form: .clause_1_3),
                       "the pages are rendered from the very clause that is attached")
        XCTAssertTrue(renderedXML.contains("PDF/A-3"), "the clause names the delivered PDF/A-3")
        XCTAssertEqual(check.sources, [request.pdfData], "the check ran on the very PDF/A that is signed")
        XCTAssertEqual(check.attachments, [clause.attachment])
        XCTAssertNil(try XCTUnwrap(provider.recordRequests.first).appendedClause)

        let row = try XCTUnwrap(settingsStore.evidenceStore.record(id: store.currentRecordID))
        XCTAssertEqual(row.status, .processed)
        XCTAssertEqual(row.formPack?.recordVersion, "1.2")
        XCTAssertTrue(row.attestationXML.contains(#"<ItemCode>3</ItemCode><ItemName Language="sk">PDF/A-3</ItemName>"#),
                      "record 1.2 names the delivered PDF/A-3")
        XCTAssertEqual(row.clientOutput, .singlePDF)
        XCTAssertEqual(row.revisionOneLength, request.pdfData.count)
        XCTAssertEqual(row.pdfFileName, "Zmluva o dielo.pdf")
        XCTAssertEqual(row.deliveredFileName, "Zmluva o dielo.pdf")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Zmluva o dielo.pdf"])
        XCTAssertNil(store.recordFirstPending)
    }

    /// "Dokončiť konverziu" finishes with the output chosen when the conversion started, the
    /// clause rendered then and the name the record carries.
    func testResumeSignsStoredClauseAndKeepsRecordedName() async throws {
        try requireXMLLint()
        let (settingsStore, _) = makeTestModeSettingsStore()
        let provider = SinglePDFRecordingProvider()
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore, output: .singlePDF)
        let renderer = StubClausePageRenderer()
        store.clausePageRenderer = renderer
        let check = CheckRecorder(status: 0, stderr: "")
        store.pdfClauseCheckRunner = check.runner
        let directory = makeTemporaryDirectory("record-first-single-pdf-resume")
        store.outputDirectoryOverride = directory
        seedNumber(store: store, settingsStore: settingsStore)
        store.recordFirstLookup = { id in .row(try! XCTUnwrap(settingsStore.evidenceStore.record(id: id))) }

        await store.authorizeAndSign()

        XCTAssertTrue(store.awaitsEZZKInBackground, store.lastError ?? "")
        let pending = try XCTUnwrap(store.recordFirstPending, store.lastError ?? "")
        XCTAssertEqual(pending.clientOutput, .singlePDF)
        let storedClause = try XCTUnwrap(pending.appendedClause)
        let fixedTarget = try XCTUnwrap(pending.fixedTarget)
        XCTAssertEqual(fixedTarget, directory.appendingPathComponent("Zmluva o dielo.pdf"))
        XCTAssertTrue(provider.clientRequests.isEmpty)
        let recordRequest = try XCTUnwrap(provider.recordRequests.first)
        XCTAssertEqual(recordRequest.timestampServers, [TimestampAuthority.zakoURL],
                       "the record asks the same authority")

        // Meanwhile the setting changes and a file takes the fixed name; EZZK processes the record.
        settingsStore.settings.zakoClientOutput = .asicContainer
        try Data("earlier".utf8).write(to: fixedTarget)
        var row = try XCTUnwrap(settingsStore.evidenceStore.record(id: store.currentRecordID))
        row.status = .processed
        row.updatedAt = Date()
        settingsStore.evidenceStore.upsert(row)

        await store.authorizeAndSign()

        XCTAssertEqual(store.step, .done, store.lastError ?? "")
        XCTAssertEqual(provider.recordRequests.count, 1, "the record is never signed twice")
        XCTAssertEqual(renderer.renderedXML.count, 1, "the clause pages are not rendered again")
        XCTAssertEqual(check.calls, 1)
        let request = try XCTUnwrap(provider.clientRequests.first)
        XCTAssertEqual(provider.clientRequests.count, 1)
        XCTAssertEqual(request.outputFormat, .embeddedPAdES)
        XCTAssertEqual(request.appendedClause, storedClause)
        XCTAssertTrue(request.extraFiles.isEmpty)
        XCTAssertTrue(request.includeTimestamp, "outside Demo the one PDF is always Baseline T")
        XCTAssertEqual(request.timestampServers, [TimestampAuthority.zakoURL])
        XCTAssertEqual(request.tsaURL, TimestampAuthority.zakoURL)
        XCTAssertEqual(try Data(contentsOf: fixedTarget), Data("earlier".utf8), "an existing file is never replaced")
        let outputs = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        XCTAssertEqual(outputs, ["Zmluva o dielo.pdf", "Zmluva o dielo (2).pdf"])
        let finished = try XCTUnwrap(settingsStore.evidenceStore.record(id: store.currentRecordID))
        XCTAssertEqual(finished.pdfFileName, "Zmluva o dielo.pdf", "the name the record carries")
        XCTAssertEqual(finished.deliveredFileName, "Zmluva o dielo (2).pdf")
        XCTAssertEqual(finished.clientOutput, .singlePDF)
        XCTAssertEqual(finished.revisionOneLength, request.pdfData.count)
        XCTAssertNil(store.recordFirstPending)
    }

    func testRecordFirstSignedResultThatChangedThePDFAKeepsThePendingConversion() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = SinglePDFRecordingProvider()
        provider.changesPrefix = true
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore, output: .singlePDF)
        store.clausePageRenderer = StubClausePageRenderer()
        store.pdfClauseCheckRunner = CheckRecorder(status: 0, stderr: "").runner
        let directory = makeTemporaryDirectory("record-first-single-pdf-prefix")
        store.outputDirectoryOverride = directory

        await store.authorizeAndSign()

        XCTAssertEqual(store.lastError,
                       SigningError.signingFailed(ZakoSessionStore.recordFirstSinglePDFPrefixChangedMessage).errorDescription)
        XCTAssertNotEqual(store.step, .done)
        XCTAssertEqual(store.recordFirstPending?.stage, .signingClientContainer, "the conversion can be finished later")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testUnconfirmedClientSignatureKeepsTheProcessedRecordWithoutRetryAdvice() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = OrderRecordingProvider(clientError: .signatureOutcomeUnknown)
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore)
        let service = try XCTUnwrap(settingsStore.ezzkService as? MockEZZKService)

        await store.authorizeAndSign()

        XCTAssertEqual(provider.kinds, [.record, .client])
        XCTAssertEqual(service.submittedRecords.count, 1)
        XCTAssertEqual(settingsStore.evidenceStore.record(id: store.currentRecordID)?.status, .processed)
        XCTAssertEqual(store.recordFirstPending?.stage, .signingClientContainer)
        let message = try XCTUnwrap(store.lastError)
        XCTAssertTrue(message.contains("Záznam o konverzii zostáva v EZZK"), message)
        XCTAssertTrue(message.contains("Podpis neopakujte"), message)
        XCTAssertFalse(message.contains("Dokončiť konverziu"), message)
        XCTAssertFalse(message.contains("novú konverziu"), message)
    }

    func testUnconfirmedRecordMessageKeepsClientAndSubmissionStatusWithoutRetryAdvice() {
        let message = ZakoSessionStore.recordUnsignedMessage(SigningError.signatureOutcomeUnknown)
        XCTAssertTrue(message.contains("Dokumenty pre klienta sú podpísané a uložené"), message)
        XCTAssertTrue(message.contains("Do EZZK sa nič neodoslalo"), message)
        XCTAssertTrue(message.contains("Podpis neopakujte"), message)
        XCTAssertFalse(message.contains("podpíšte znova"), message)
        XCTAssertFalse(message.contains("novou konverziou"), message)
        let rejection = ZakoSessionStore.recordUnsignedMessage(SigningError.signingFailed("Karta odmietla podpis."))
        XCTAssertTrue(rejection.contains("podpíšte znova"), rejection)
    }

    /// The client signature fails after EZZK processed the record: the message says the record stays
    /// in EZZK and how to go on; a resume without the engine's one-PDF support refuses the same way.
    func testFailedClientSignatureAfterTheRecordSaysHowToGoOn() async throws {
        try requireXMLLint()
        let settingsStore = makeSettingsStore()
        let provider = SinglePDFRecordingProvider()
        provider.refusesClient = true
        settingsStore.useRealSigningProvider(provider)
        let store = try makeReadyStore(settingsStore: settingsStore, output: .singlePDF)
        store.clausePageRenderer = StubClausePageRenderer()
        store.pdfClauseCheckRunner = CheckRecorder(status: 0, stderr: "").runner
        store.outputDirectoryOverride = makeTemporaryDirectory("record-first-single-pdf-client-failed")

        await store.authorizeAndSign()

        XCTAssertEqual(store.recordFirstPending?.stage, .signingClientContainer)
        let failure = SigningError.signingFailed("Karta bola vybratá počas podpisu.")
        XCTAssertEqual(store.lastError, RecordFirstClientSignatureError(failure).errorDescription)
        let message = try XCTUnwrap(store.lastError)
        XCTAssertTrue(message.contains("Záznam o konverzii zostáva v EZZK"), message)
        XCTAssertTrue(message.contains("Dokončiť konverziu"), message)
        XCTAssertTrue(message.contains("novú konverziu"), message)

        settingsStore.useRealSigningProvider(NoAppendedClauseProvider())

        await store.authorizeAndSign()

        XCTAssertEqual(store.lastError,
                       RecordFirstClientSignatureError(SigningError.signingFailed(ZakoSinglePDFDelivery.engineRefusal))
                           .errorDescription)
        XCTAssertEqual(store.recordFirstPending?.stage, .signingClientContainer, "the conversion can still be finished")
        XCTAssertNotEqual(store.step, .done)
    }

    // MARK: - Fixtures

    private static let optionsReply = #"<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope" xmlns:a="http://www.w3.org/2005/08/addressing">"#
        + #"<s:Header><a:Action s:mustUnderstand="1">http://www.ditec.sk/IEZZKService/IEZZKService/GetOptionsResponse</a:Action></s:Header><s:Body><GetOptionsResponse xmlns="http://www.ditec.sk/IEZZKService"/></s:Body></s:Envelope>"#

    private func requireXMLLint() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xmllint") else {
            throw XCTSkip("xmllint is needed for schema validation of the clause and the record.")
        }
    }

    /// Testovacia evidencia: the server time comes from the script; sending the record finds no
    /// credentials, so the record stays signed and the conversion waits.
    private func makeTestModeSettingsStore() -> (AppSettingsStore, ScriptedTransport) {
        let transport = ScriptedTransport([Self.optionsReply])
        let controller = EZZKAccountController(mode: .test, credentialStore: MemoryCredentialStore(),
                                               transportFactory: { _ in transport }, productionPolicy: .refused)
        return (makeSettingsStore(ezzkAccountController: controller), transport)
    }

    /// A number this app allocated earlier in Testovacia evidencia, kept in the pool.
    @discardableResult
    private func seedNumber(store: ZakoSessionStore, settingsStore: AppSettingsStore) -> String {
        let number = "1563-261117-8"
        let allocatedAt = Date()
        settingsStore.evidenceNumberPool.add(.init(number: number, mode: .test, allocatedAt: allocatedAt))
        store.attestation.evidenceNumber = number
        store.attestation.evidenceNumberAllocatedAt = allocatedAt
        store.attestation.evidenceNumberMode = .test
        return number
    }

    private func makeReadyStore(settingsStore: AppSettingsStore, preview: Bool = true,
                                output: AppSettings.ZakoClientOutput? = nil) throws -> ZakoSessionStore {
        let original = settingsStore.settings
        addTeardownBlock { await MainActor.run { settingsStore.settings = original } }
        settingsStore.settings.learnFromReviews = false
        settingsStore.settings.zakoRecordFirstPreview = preview
        if let output { settingsStore.settings.zakoClientOutput = output }
        let a4 = CGSize(width: 595, height: 842)
        let data = TestPDFBuilderApp.build(pages: [
            (a4, { ctx, size in TestPDFBuilderApp.text("Zmluva o dielo", at: CGPoint(x: 60, y: size.height - 90), size: 16)(ctx, size) }),
            (a4, { ctx, size in TestPDFBuilderApp.text("Podpisy zmluvných strán", at: CGPoint(x: 60, y: size.height - 90), size: 16)(ctx, size) })
        ])
        let bank = ExampleBank(directory: makeTemporaryDirectory("record-first-bank"))
        let store = ZakoSessionStore(settingsStore: settingsStore, exampleBank: bank)
        store.document = try XCTUnwrap(PDFDocument(data: data))
        store.documentData = data
        store.analysis = PDFAnalysisEngine().analyze(document: try XCTUnwrap(store.document))
        store.inputSignatureInspection = .completed(signatures: [])
        store.markPageReviewed(0)
        store.markPageReviewed(1)
        store.confirmNoSecurityElements()
        store.attestation.originalDocumentName = "Zmluva o dielo"
        store.attestation.originalDocumentTypeLabel = "Zmluva"
        store.attestation.originConfirmed = true
        store.attestation.numberOfSheets = 1
        store.attestation.nonEmptyPageCount = store.analysis.nonEmptyPages
        store.attestation.paperSizeBreakdown = [.init(sizeClass: .a4Portrait, sheets: 1)]
        store.attestation.newDocumentName = "Zmluva o dielo.pdf"
        store.attestation.newDocumentFormatLabel = "PDF/A-2"
        store.attestation.performingPerson = AdvocateProfile(fullName: "JUDr. Test Testovací",
                                                             position: "advokát",
                                                             registrationNumber: "4321",
                                                             ico: "35764102")
        store.attestation.usedDeviceDescription = "Skenovanie / import do aplikácie Chevron7"
        store.identities = [SigningIdentityInfo(id: "demo", label: "Test mandátny certifikát",
                                                issuerSummary: "Test CA", isMandateCertificate: true,
                                                isQualified: true)]
        store.selectedIdentityID = "demo"
        store.includeQualifiedTimestamp = false
        store.step = .authorize
        return store
    }
}

/// Signs with the Demo provider and records which document each request signed.
private final class OrderRecordingProvider: QualifiedSigningProviding, @unchecked Sendable {
    enum Kind: Equatable { case record, client }
    private let lock = NSLock()
    private let clientError: SigningError?
    private var received: [Kind] = []
    private let demo = DemoSigningProvider()
    nonisolated(unsafe) var refusesRecord = false
    nonisolated(unsafe) var duringClientSigning: (@MainActor () async throws -> Void)?
    nonisolated(unsafe) var onRecordSigning: (@MainActor () -> Void)?
    nonisolated(unsafe) var onClientSigning: (@MainActor () -> Void)?

    init(clientError: SigningError? = nil) { self.clientError = clientError }

    var kinds: [Kind] { lock.withLock { received } }

    func availableIdentities() async -> [SigningIdentityInfo] { [] }

    func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        let kind: Kind = request.signsAsRecordContainer ? .record : .client
        lock.withLock { received.append(kind) }
        if kind == .client, let clientError { throw clientError }
        if kind == .record, refusesRecord {
            throw SigningError.signingFailed("Karta bola vybratá počas podpisu záznamu.")
        }
        if kind == .record, let onRecordSigning { await onRecordSigning() }
        if kind == .client, let duringClientSigning { try await duringClientSigning() }
        if kind == .client, let onClientSigning { await onClientSigning() }
        var local = request
        local.includeTimestamp = false
        return try await demo.sign(local)
    }
}

/// Stands in for the engine's PDF/A check of the appended clause: answers with a fixed exit
/// status and remembers what it was asked to check.
private final class CheckRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var checkedSources: [Data] = []
    private var checkedAttachments: [Data] = []
    private var signedBefore: [Int] = []
    private let status: Int32
    private let stderr: String
    private let provider: SinglePDFRecordingProvider?

    init(status: Int32, stderr: String, provider: SinglePDFRecordingProvider? = nil) {
        self.status = status
        self.stderr = stderr
        self.provider = provider
    }

    var calls: Int { lock.withLock { checkedSources.count } }
    var sources: [Data] { lock.withLock { checkedSources } }
    var attachments: [Data] { lock.withLock { checkedAttachments } }
    /// How many signing requests the provider had received when each check ran.
    var requestsBeforeCheck: [Int] { lock.withLock { signedBefore } }

    var runner: PdfClauseCheckRunner {
        PdfClauseCheckRunner(launch: { [self] arguments in
            // PdfClauseAppender <source> <pages> <attachment> <name> <mime>
            let source = (try? Data(contentsOf: URL(fileURLWithPath: arguments[1]))) ?? Data()
            let attachment = (try? Data(contentsOf: URL(fileURLWithPath: arguments[3]))) ?? Data()
            let before = provider?.requests.count ?? 0
            lock.withLock {
                checkedSources.append(source)
                checkedAttachments.append(attachment)
                signedBefore.append(before)
            }
            return (status, stderr)
        })
    }
}

/// A provider without the engine's one-PDF support, as the Demo signer.
private final class NoAppendedClauseProvider: QualifiedSigningProviding, @unchecked Sendable {
    private let demo = DemoSigningProvider()
    func availableIdentities() async -> [SigningIdentityInfo] { [] }
    func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        try await demo.sign(request)
    }
}
