// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

@testable import Chevron7Kit
import Chevron7TestSupport
import Darwin
import Foundation
import XCTest
@testable import Chevron7App

/// Register konverzií, ZaKo and the periodic check all move register rows through one
/// `EZZKStatusChecker`, which applies the submission coordinator's rules, keeps each row
/// to one action at a time and checks a row only against the EZZK that allocated it.
@MainActor
final class EvidenceSubmissionFlowTests: XCTestCase {
    private let container = Data("PK-signed-record".utf8)

    // MARK: - Register "Odoslať"

    /// The part A dashboard turned every error into "Odoslanie zlyhalo". A lost connection
    /// may have delivered the record, so it becomes an unknown outcome that is looked up,
    /// never resent and never marked failed.
    func testSubmitPendingNeverMarksUnknownAsFailed() async throws {
        let clock = TestClock("2026-09-24T08:00:00Z")
        let submitter = ScriptedSubmitter([.failure(EZZKError.outcomeUnknown),
                                           .failure(URLError(.networkConnectionLost))])
        let lookup = ScriptedLookup([.failure(EZZKError.networkFailure("offline"))])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        let signed = try addRow(.signed, number: "1563-260924-1", to: store, clock: clock)
        let queued = try addRow(.queuedForSubmission, number: "1563-260924-2", to: store, clock: clock)
        var recent = try addRow(.outcomeUnknown, number: "1563-260924-3", to: store, clock: clock)
        recent.updatedAt = clock.now.addingTimeInterval(-60)
        store.upsert(recent)

        let first = await checker.submitPending()

        XCTAssertEqual(store.record(id: signed.id)?.status, .outcomeUnknown)
        XCTAssertEqual(store.record(id: queued.id)?.status, .outcomeUnknown)
        XCTAssertEqual(store.record(id: recent.id)?.status, .outcomeUnknown)
        XCTAssertEqual(submitter.calls, 2, "the row whose outcome is already unknown is never resent")
        XCTAssertEqual(lookup.calls, 0, "an unknown outcome younger than five minutes is not looked up yet")
        XCTAssertEqual(first.unknown, 3)
        XCTAssertEqual(first.accepted, 0)

        // Ten minutes later the lookup runs; it fails, so the rows stay unknown and unsent.
        clock.advance(by: 10 * 60)
        let second = await checker.submitPending()

        XCTAssertEqual(submitter.calls, 2, "nothing is sent while the outcome is unknown")
        XCTAssertEqual(lookup.calls, 3)
        for row in store.records {
            XCTAssertEqual(row.status, .outcomeUnknown, "\(row.evidenceNumber ?? "")")
            XCTAssertNotEqual(row.status, .submissionFailed)
        }
        XCTAssertEqual(second.unknown, 3)
    }

    /// Accepted rows update the pool, and an unknown row the lookup finds is never sent again.
    func testSubmitPendingSendsQueuedRowsAndResolvesUnknownOnesByLookup() async throws {
        let clock = TestClock("2026-09-24T08:00:00Z")
        let receipt = EZZKSOAPSubmissionReceipt(messageID: "m-1", submittedAt: clock.now)
        let submitter = ScriptedSubmitter([.success(receipt)])
        let lookup = ScriptedLookup([.success(EZZKRecordLookup(isProcessed: false, info: nil))])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        pool.add(.init(number: "1563-260924-1", mode: .test, allocatedAt: clock.now))
        let queued = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        var unknown = try addRow(.outcomeUnknown, number: "1563-260924-2", to: store, clock: clock)
        unknown.updatedAt = clock.now.addingTimeInterval(-10 * 60)
        store.upsert(unknown)

        let summary = await checker.submitPending()

        XCTAssertEqual(store.record(id: queued.id)?.status, .acceptedForProcessing)
        XCTAssertEqual(store.record(id: queued.id)?.submissionMessageID, "m-1")
        XCTAssertEqual(store.record(id: unknown.id)?.status, .acceptedForProcessing)
        XCTAssertEqual(submitter.calls, 1, "the record EZZK already has is not sent again")
        XCTAssertEqual(summary.accepted, 2)
        XCTAssertNil(pool.reusable(mode: .test, at: clock.now, excluding: []),
                     "a consumed number is never offered again")
    }

    func testInterruptedSubmissionIsLookedUpAfterRestartBeforeAnyRetry() async throws {
        for initial in [EvidenceRecord.Status.queuedForSubmission, .rejected] {
            let clock = TestClock("2026-09-24T10:00:00Z")
            let submitter = SuspendingSubmitter(.init(messageID: "m-1", submittedAt: clock.now))
            let lookup = ScriptedLookup([.success(.init(isProcessed: true, info: nil))])
            let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
            var row = try addRow(initial, number: "1563-260924-1", to: store, clock: clock)
            if initial == .queuedForSubmission {
                row.lastLookupAt = clock.now
                store.upsert(row)
            }

            let sending = Task {
                initial == .rejected ? await checker.resend(id: row.id) : await checker.submit(id: row.id)
            }
            try await submitter.waitUntilSending()
            // Another register write during the request must preserve the marker.
            do {
                try addRow(.processed, number: "1563-260924-2", to: store, clock: clock)
            } catch {
                submitter.release()
                throw error
            }
            let (reopened, reloaded) = makeChecker(mode: .test, submitter: submitter, lookup: lookup,
                                                   clock: clock, directory: storeRoot)
            let saved = reloaded.record(id: row.id)
            XCTAssertEqual(saved?.status, .outcomeUnknown)
            XCTAssertNil(saved?.lastLookupAt)
            XCTAssertNil(saved?.automaticSubmissionAttempts)

            await reopened.runOnce()
            XCTAssertEqual(submitter.calls, 1)
            XCTAssertEqual(lookup.calls, 0)
            clock.advance(by: 300)
            await reopened.runOnce()
            XCTAssertEqual(lookup.numbers, ["1563-260924-1"])
            XCTAssertEqual(reloaded.record(id: row.id)?.status, .processed)
            XCTAssertEqual(submitter.calls, 1)
            submitter.release()
            _ = await sending.value
            XCTAssertEqual(LocalEvidenceStore(directory: storeRoot).record(id: row.id)?.status, .processed)
        }
    }

    func testUnwritableRegisterPreventsSendingAndPreservesQueue() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([.success(.init(messageID: "m-1", submittedAt: clock.now))])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        let file = storeRoot.appendingPathComponent("Evidence/register.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        let result = await checker.submit(id: row.id)
        XCTAssertNotNil(result.refusal)
        let batch = await checker.submitPending()
        XCTAssertNotNil(batch.refusal)
        await checker.runOnce()
        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(store.record(id: row.id)?.status, .queuedForSubmission)
        XCTAssertFalse(checker.hasWorkInFlight)
    }

    func testManualBatchStopsAtModeChangeWithoutSubmittingProductionRows() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = SuspendingSubmitter(.init(messageID: "test", submittedAt: clock.now))
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]),
                                           clock: clock, sendsInProduction: true)
        let production = try addRow(.queuedForSubmission, number: "1563-260924-2", mode: .production, to: store, clock: clock)
        try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        let sending = Task { await checker.submitPending() }
        try await submitter.waitUntilSending()
        currentMode = .production
        submitter.release()

        let result = await sending.value
        XCTAssertEqual(coordinatorModes, [.test])
        XCTAssertEqual(submitter.calls, 1)
        XCTAssertEqual(result.accepted, 1)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertFalse(result.isSuccess)
        XCTAssertEqual(store.record(id: production.id)?.status, .queuedForSubmission)
    }

    func testModeSwitchDuringUnknownLookupPreventsSameActionResubmission() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let lookup = SuspendingLookup(error: .serviceRejected(code: 105, message: "Chýba"))
        let submitter = ScriptedSubmitter([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        let row = try addRow(.outcomeUnknown, number: "1563-260924-1", to: store, clock: clock)
        clock.advance(by: 300)
        let sending = Task { await checker.submit(id: row.id) }
        try await lookup.waitUntilLooking()
        currentMode = .production
        lookup.release()
        _ = await sending.value

        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(store.record(id: row.id)?.status, .queuedForSubmission)
        XCTAssertEqual(lookup.numbers, ["1563-260924-1"])
    }

    func testAutomaticAttemptLimitSurvivesReopeningUntilBratislavaMidnight() async throws {
        let clock = TestClock("2026-09-24T21:59:00Z")
        let submitter = ScriptedSubmitter([])
        let lookup = ScriptedLookup([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        for _ in 0..<3 { await checker.runOnce() }
        XCTAssertEqual(submitter.calls, 3)
        let (reopened, reloaded) = makeChecker(mode: .test, submitter: submitter, lookup: lookup,
                                               clock: clock, directory: storeRoot)
        XCTAssertEqual(reloaded.record(id: row.id)?.status, .queuedForSubmission)
        XCTAssertEqual(reloaded.record(id: row.id)?.automaticSubmissionAttempts, Array(repeating: clock.now, count: 3))
        let path = try XCTUnwrap(row.recordContainerPath)
        let file = storeRoot.appendingPathComponent("Evidence").appendingPathComponent(path)
        try FileManager.default.removeItem(at: file)
        await reopened.runOnce()
        _ = await reopened.submit(id: row.id, automatic: true)
        XCTAssertEqual(reloaded.record(id: row.id)?.status, .queuedForSubmission)
        XCTAssertEqual(submitter.calls, 3, "The periodic loop and the record-first watcher share a limit.")
        try container.write(to: file)
        _ = await reopened.submit(id: row.id)
        await reopened.runOnce()
        XCTAssertEqual(submitter.calls, 4, "A manual retry is allowed without resetting the automatic budget.")
        clock.advance(by: 60)
        await reopened.runOnce()
        XCTAssertEqual(submitter.calls, 5)
        XCTAssertEqual(reloaded.record(id: row.id)?.status, .late)
        XCTAssertEqual(reloaded.record(id: row.id)?.automaticSubmissionAttempts, [clock.now])
    }

    func testRestartedRecordFirstWatcherChargesAnAutomaticAttempt() async throws {
        let controller = EZZKAccountController(mode: .test, credentialStore: MemoryCredentialStore(),
            transportFactory: { _ in ScriptedTransport([]) }, productionPolicy: .refused)
        let settings = makeSettingsStore(ezzkAccountController: controller)
        let clock = TestClock("2026-09-24T10:00:00Z")
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", to: settings.evidenceStore, clock: clock)
        try settings.recordFirstPendingStore.save(RecordFirstPendingStoreTests.samplePending(
            id: row.id, signedAt: Date(), number: "1563-260924-1"))
        let restarted = makeRestartedSettingsStore(from: settings)
        let watcher = RecordFirstWatcher(settingsStore: restarted, isBusy: { _ in false }, notifier: nil)
        await watcher.runOnce()
        let saved = try XCTUnwrap(restarted.evidenceStore.record(id: row.id))
        XCTAssertEqual(saved.automaticSubmissionAttempts?.count, 1)
    }

    func testInterruptedThirdAutomaticAttemptRemainsChargedAfterLookup105() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let lookup = ScriptedLookup([.failure(EZZKError.serviceRejected(code: 105, message: "Chýba"))])
        let offline = ScriptedSubmitter([])
        let (checker, store) = makeChecker(mode: .test, submitter: offline, lookup: lookup, clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        _ = await checker.submit(id: row.id, automatic: true)
        await checker.runOnce()
        XCTAssertEqual(offline.calls, 2)

        let submitter = SuspendingSubmitter(.init(messageID: "late", submittedAt: clock.now))
        let (third, _) = makeChecker(mode: .test, submitter: submitter, lookup: lookup,
                                     clock: clock, directory: storeRoot)
        let sending = Task { await third.runOnce() }
        try await submitter.waitUntilSending()
        // Snapshot only the synthetic register as it stood before a reply.
        let interrupted = makeTemporaryDirectory("third-attempt")
        do {
            defer { submitter.release() }
            try FileManager.default.copyItem(at: storeRoot.appendingPathComponent("Evidence"),
                                             to: interrupted.appendingPathComponent("Evidence"))
        }
        await sending.value
        let (reopened, reloaded) = makeChecker(mode: .test, submitter: submitter, lookup: lookup,
                                               clock: clock, directory: interrupted)
        XCTAssertEqual(reloaded.record(id: row.id)?.status, .outcomeUnknown)
        XCTAssertEqual(reloaded.record(id: row.id)?.automaticSubmissionAttempts?.count, 3)
        clock.advance(by: 300)
        await reopened.runOnce()
        XCTAssertEqual(lookup.numbers, ["1563-260924-1"])
        XCTAssertEqual(reloaded.record(id: row.id)?.status, .queuedForSubmission)
        let (afterLookup, afterRestart) = makeChecker(mode: .test, submitter: submitter, lookup: lookup,
                                                      clock: clock, directory: interrupted)
        await afterLookup.runOnce()
        _ = await afterLookup.submit(id: row.id, automatic: true)
        XCTAssertEqual(afterRestart.record(id: row.id)?.automaticSubmissionAttempts?.count, 3)
        XCTAssertEqual(submitter.calls, 1, "The interrupted send already used the last automatic attempt.")
    }

    func testOnlyProvenPreDispatchCancellationRefundsAnAutomaticAttempt() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([.failure(EZZKError.networkFailure("offline")),
                                           .failure(EZZKSubmissionCancelledBeforeSend()),
                                           .failure(CancellationError())])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        await checker.runOnce()
        await checker.runOnce()
        let cancelled = LocalEvidenceStore(directory: storeRoot).record(id: row.id)
        XCTAssertEqual(cancelled?.status, .queuedForSubmission)
        XCTAssertEqual(cancelled?.automaticSubmissionAttempts, [clock.now])
        await checker.runOnce()
        let uncertain = LocalEvidenceStore(directory: storeRoot).record(id: row.id)
        XCTAssertEqual(uncertain?.status, .outcomeUnknown)
        XCTAssertEqual(uncertain?.automaticSubmissionAttempts, [clock.now, clock.now])
    }

    func testSubmitRefusesARowOfAnotherModeAndARowAlreadyInFlight() async throws {
        let clock = TestClock("2026-09-24T08:00:00Z")
        let submitter = SuspendingSubmitter(EZZKSOAPSubmissionReceipt(messageID: "m-2", submittedAt: clock.now))
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let demoRow = try addRow(.queuedForSubmission, number: "1563-260924-5", mode: .demo, to: store, clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-6", to: store, clock: clock)

        let otherMode = await checker.submit(id: demoRow.id)
        XCTAssertEqual(otherMode.refusal, EZZKStatusChecker.recordFromOtherModeMessage)
        XCTAssertEqual(store.record(id: demoRow.id)?.status, .queuedForSubmission)

        let sending = Task { await checker.submit(id: row.id) }
        try await submitter.waitUntilSending()
        XCTAssertTrue(checker.isBusy(row.id))

        let second = await checker.submit(id: row.id)
        XCTAssertEqual(second.refusal, EZZKStatusChecker.rowBusyMessage)
        await checker.runOnce()
        XCTAssertEqual(submitter.calls, 1, "neither the Register nor the checker touches a row in flight")

        submitter.release()
        let first = await sending.value
        XCTAssertEqual(first.record?.status, .acceptedForProcessing)
        XCTAssertFalse(checker.isBusy(row.id))
    }

    /// ZaKo's "Odoslať do EZZK" and the Register go through the same send: a row whose
    /// allocation day ended is marked late before it is sent, and stays late when nothing
    /// reached EZZK.
    func testManualSubmitMarksAPastDayRowLateFirst() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([.failure(EZZKError.networkFailure("offline"))])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        var row = try addRow(.queuedForSubmission, number: "1563-260923-2", to: store, clock: clock)
        row.evidenceNumberAllocatedAt = clock.now.addingTimeInterval(-24 * 3600)
        store.upsert(row)

        let result = await checker.submit(id: row.id)

        XCTAssertEqual(submitter.calls, 1, "a late row is still sent (ruling R12)")
        XCTAssertEqual(result.record?.status, .late)
        XCTAssertEqual(store.record(id: row.id)?.status, .late)
    }

    func testPendingSummaryFeedbackNamesEveryOutcome() {
        var summary = EZZKStatusChecker.PendingSummary()
        XCTAssertEqual(summary.feedback, "Žiadny záznam nečaká na odoslanie.")
        XCTAssertFalse(summary.isSuccess)

        summary.accepted = 2
        XCTAssertEqual(summary.feedback, "Prijaté na spracovanie v EZZK: 2.")
        XCTAssertTrue(summary.isSuccess)

        summary.unknown = 1
        summary.waiting = 1
        summary.rejected = 1
        summary.unsigned = 1
        summary.skipped = 1
        XCTAssertEqual(summary.feedback,
                       "Prijaté na spracovanie v EZZK: 2. Výsledok neznámy, overí sa v EZZK: 1. Čaká na odoslanie: 1. Odmietnuté v EZZK: 1. Záznam nepodpísaný: 1. Preskočené (iný režim EZZK, súbežná akcia alebo zrušenie): 1.")
        XCTAssertFalse(summary.isSuccess)

        summary.refusal = "Register konverzií sa nepodarilo načítať."
        XCTAssertEqual(summary.feedback, "Register konverzií sa nepodarilo načítať.")
        XCTAssertFalse(summary.isSuccess)
    }

    func testDisplayingNextCheckNeverBuildsAService() throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let (checker, store) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]),
                                           lookup: ScriptedLookup([]), clock: clock)
        var row = try addRow(.acceptedForProcessing, number: "1563-260924-1", to: store, clock: clock)
        XCTAssertNil(checker.nextStatusCheck(for: row))
        row.submittedAt = clock.now
        for mode in AppSettings.EZZKMode.allCases.map(Optional.some) + [nil] {
            row.ezzkMode = mode
            for status in EvidenceRecord.Status.allCases {
                row.status = status
                let scheduled = status == .acceptedForProcessing || status == .outcomeUnknown
                XCTAssertEqual(checker.nextStatusCheck(for: row), scheduled ? clock.now.addingTimeInterval(300) : nil)
            }
        }
        XCTAssertTrue(coordinatorModes.isEmpty)
    }

    // MARK: - Periodic check

    func testPeriodicPassHandlesEveryActionableStatusAmongInactiveRows() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let receipt = EZZKSOAPSubmissionReceipt(messageID: "test", submittedAt: clock.now)
        let submitter = ScriptedSubmitter(Array(repeating: .success(receipt), count: 4))
        let lookup = ScriptedLookup([.success(EZZKRecordLookup(isProcessed: true, info: nil))])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        for (index, status) in EvidenceRecord.Status.allCases.enumerated() {
            var row = try addRow(status, number: "1563-260924-\(index + 1)", to: store, clock: clock)
            if status == .acceptedForProcessing {
                row.submittedAt = clock.now
                store.upsert(row)
            }
        }
        let before = store.records
        clock.advance(by: 10 * 60)

        await checker.runOnce()

        XCTAssertEqual(submitter.calls, 4)
        XCTAssertEqual(lookup.calls, 2)
        XCTAssertEqual(checker.changeCount, 6)
        for row in before {
            let updated = try XCTUnwrap(store.record(id: row.id))
            switch row.status {
            case .signed, .queuedForSubmission, .submissionFailed, .late:
                XCTAssertEqual(updated.status, .acceptedForProcessing)
            case .outcomeUnknown, .acceptedForProcessing:
                XCTAssertEqual(updated.status, .processed)
            case .draft, .awaitingNumber, .readyToSign, .submitted, .processed, .rejected, .recordUnsigned:
                XCTAssertEqual(updated.status, row.status)
                XCTAssertEqual(updated.updatedAt, row.updatedAt)
            }
        }
    }

    func testStatusCheckerRefreshesDueAcceptedRows() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let lookup = ScriptedLookup([.success(EZZKRecordLookup(isProcessed: true, info: nil))])
        let submitter = ScriptedSubmitter([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        var due = try addRow(.acceptedForProcessing, number: "1563-260924-1", to: store, clock: clock)
        due.submittedAt = clock.now.addingTimeInterval(-10 * 60)
        store.upsert(due)
        var fresh = try addRow(.acceptedForProcessing, number: "1563-260924-2", to: store, clock: clock)
        fresh.submittedAt = clock.now.addingTimeInterval(-60)
        store.upsert(fresh)
        var checkedRecently = try addRow(.acceptedForProcessing, number: "1563-260924-3", to: store, clock: clock)
        checkedRecently.submittedAt = clock.now.addingTimeInterval(-2 * 3600)
        checkedRecently.lastLookupAt = clock.now.addingTimeInterval(-10 * 60)
        store.upsert(checkedRecently)
        let processed = try addRow(.processed, number: "1563-260924-4", to: store, clock: clock)

        await checker.runOnce()

        XCTAssertEqual(lookup.numbers, ["1563-260924-1"], "only the row whose check is due is looked up")
        XCTAssertEqual(store.record(id: due.id)?.status, .processed)
        XCTAssertEqual(store.record(id: due.id)?.lastLookupAt, clock.now)
        XCTAssertEqual(store.record(id: fresh.id)?.status, .acceptedForProcessing)
        XCTAssertNil(store.record(id: fresh.id)?.lastLookupAt)
        XCTAssertEqual(store.record(id: checkedRecently.id)?.lastLookupAt, checkedRecently.lastLookupAt)
        XCTAssertEqual(store.record(id: processed.id)?.status, .processed)
        XCTAssertEqual(submitter.calls, 0)
    }

    /// An unknown outcome is looked up once its check is due; EZZK does not know the number
    /// (105), so the row is queued again and the next pass sends it.
    func testStatusCheckerResolvesDueUnknownRowsAndSendsThemNextPass() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let lookup = ScriptedLookup([.failure(EZZKError.serviceRejected(code: 105, message: "Neznáme evidenčné číslo"))])
        let submitter = ScriptedSubmitter([.success(EZZKSOAPSubmissionReceipt(messageID: "m-3", submittedAt: clock.now))])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        var unknown = try addRow(.outcomeUnknown, number: "1563-260924-1", to: store, clock: clock)
        unknown.updatedAt = clock.now.addingTimeInterval(-6 * 60)
        store.upsert(unknown)
        var notYet = try addRow(.outcomeUnknown, number: "1563-260924-2", to: store, clock: clock)
        notYet.updatedAt = clock.now.addingTimeInterval(-60)
        store.upsert(notYet)

        await checker.runOnce()

        XCTAssertEqual(lookup.numbers, ["1563-260924-1"])
        XCTAssertEqual(store.record(id: unknown.id)?.status, .queuedForSubmission)
        XCTAssertEqual(store.record(id: notYet.id)?.status, .outcomeUnknown)
        XCTAssertEqual(submitter.calls, 0, "a row is not sent in the pass that resolved it")

        clock.advance(by: 60)
        await checker.runOnce()
        XCTAssertEqual(store.record(id: unknown.id)?.status, .acceptedForProcessing)
        XCTAssertEqual(submitter.calls, 1)
    }

    /// A row of another mode is never sent (nor marked late by the send path), but an
    /// accepted or unknown one is still looked up, in the EZZK of its own mode: a record
    /// accepted in Production must turn processed while the advocate works in Demo. The
    /// production policy and rows from before B2 still keep the checker away.
    func testCheckerSendsOnlyInTheCurrentModeButLooksUpEveryMode() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let lookup = ScriptedLookup([.success(EZZKRecordLookup(isProcessed: true, info: nil))])
        let submitter = ScriptedSubmitter([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        var demoAccepted = try addRow(.acceptedForProcessing, number: "1563-260924-1", mode: .demo, to: store, clock: clock)
        demoAccepted.submittedAt = clock.now.addingTimeInterval(-3 * 3600)
        store.upsert(demoAccepted)
        // The test checker refuses production (`sendsInProduction` false): no lookup either.
        var productionUnknown = try addRow(.outcomeUnknown, number: "1563-260924-2", mode: .production, to: store, clock: clock)
        productionUnknown.updatedAt = clock.now.addingTimeInterval(-3 * 3600)
        store.upsert(productionUnknown)
        let demoQueued = try addRow(.queuedForSubmission, number: "1563-260924-3", mode: .demo, to: store, clock: clock)
        // A row from before B2 has no mode: nobody knows which EZZK allocated its number.
        let legacy = try addRow(.queuedForSubmission, number: "1563-260924-4", mode: nil, to: store, clock: clock)
        var yesterday = try addRow(.queuedForSubmission, number: "1563-260923-5", mode: .demo, to: store, clock: clock)
        yesterday.evidenceNumberAllocatedAt = clock.now.addingTimeInterval(-36 * 3600)
        store.upsert(yesterday)
        let before = store.records

        await checker.runOnce()

        XCTAssertEqual(lookup.numbers, ["1563-260924-1"])
        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(store.record(id: demoAccepted.id)?.status, .processed)
        XCTAssertEqual(coordinatorModes, [.demo], "the lookup targets the row's own mode, and nothing is sent in test")
        for row in before where row.id != demoAccepted.id {
            let after = try XCTUnwrap(store.record(id: row.id))
            XCTAssertEqual(after.status, row.status, "\(row.evidenceNumber ?? "")")
            XCTAssertEqual(after.updatedAt, row.updatedAt, "\(row.evidenceNumber ?? "")")
        }
        XCTAssertEqual(store.record(id: demoQueued.id)?.status, .queuedForSubmission)
        XCTAssertEqual(store.record(id: legacy.id)?.status, .queuedForSubmission)
    }

    /// The case found on 2026-09-24: a record accepted in Production stayed "Prijatý na
    /// spracovanie" because the advocate had switched to Demo, and the check skipped it.
    func testProductionRowAcceptedIsProcessedWhileDemoIsCurrent() async throws {
        let clock = TestClock("2026-09-24T17:30:00Z")
        let lookup = ScriptedLookup([.success(EZZKRecordLookup(isProcessed: true, info: nil))])
        let (checker, store) = makeChecker(mode: .demo, submitter: ScriptedSubmitter([]), lookup: lookup,
                                           clock: clock, sendsInProduction: true)
        pool.add(.init(number: "1563-260924-2", mode: .test, allocatedAt: clock.now))
        pool.add(.init(number: "1563-260924-2", mode: .production, allocatedAt: clock.now))
        var accepted = try addRow(.acceptedForProcessing, number: "1563-260924-2", mode: .production, to: store, clock: clock)
        accepted.submittedAt = clock.now.addingTimeInterval(-97 * 60)
        accepted.lastLookupAt = clock.now.addingTimeInterval(-97 * 60 + 6)
        store.upsert(accepted)

        await checker.runOnce()

        XCTAssertEqual(store.record(id: accepted.id)?.status, .processed)
        XCTAssertEqual(coordinatorModes, [.production])
        XCTAssertNil(pool.reusable(mode: .production, at: clock.now, excluding: []))
        XCTAssertEqual(pool.reusable(mode: .test, at: clock.now, excluding: [])?.number, accepted.evidenceNumber)
    }

    /// "Overiť v EZZK" on a row of another mode looks it up in its own mode's EZZK;
    /// "Odoslať" on the same kind of row stays refused.
    func testVerifyLooksUpARowOfAnotherModeInItsOwnMode() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let lookup = ScriptedLookup([.success(EZZKRecordLookup(isProcessed: true, info: nil))])
        let (checker, store) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]), lookup: lookup, clock: clock)
        var accepted = try addRow(.acceptedForProcessing, number: "1563-260924-1", mode: .demo, to: store, clock: clock)
        accepted.submittedAt = clock.now.addingTimeInterval(-60)
        store.upsert(accepted)

        let verified = await checker.verify(id: accepted.id)

        XCTAssertEqual(verified.record?.status, .processed)
        XCTAssertEqual(lookup.numbers, ["1563-260924-1"])
        XCTAssertEqual(coordinatorModes, [.demo])
        let queued = try addRow(.queuedForSubmission, number: "1563-260924-2", mode: .demo, to: store, clock: clock)
        let sent = await checker.submit(id: queued.id)
        XCTAssertEqual(sent.refusal, EZZKStatusChecker.recordFromOtherModeMessage)
    }

    func testCheckerSkipsRowsWithoutEvidenceNumber() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let row = try addRow(.queuedForSubmission, number: nil, to: store, clock: clock)

        await checker.runOnce()

        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(store.record(id: row.id)?.updatedAt, row.updatedAt)
    }

    /// A row whose allocation day ended becomes late and is still sent (EZZK accepted a
    /// late record for processing, ruling R12). Automatic resends stop after three a day;
    /// "Odoslať" in the Register still works.
    func testCheckerMarksLateRowsAndCapsAutomaticResends() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let offline = Result<EZZKSOAPSubmissionReceipt, Error>.failure(EZZKError.networkFailure("offline"))
        let submitter = ScriptedSubmitter([offline, offline, offline,
                                           .success(EZZKSOAPSubmissionReceipt(messageID: "m-4", submittedAt: clock.now))])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        var row = try addRow(.queuedForSubmission, number: "1563-260923-1", to: store, clock: clock)
        row.evidenceNumberAllocatedAt = clock.now.addingTimeInterval(-24 * 3600)
        store.upsert(row)

        for _ in 0..<5 {
            await checker.runOnce()
            clock.advance(by: 5 * 60)
        }

        XCTAssertEqual(submitter.calls, 3, "three automatic attempts a day, then the row waits for the advocate")
        XCTAssertEqual(store.record(id: row.id)?.status, .late)

        let manual = await checker.submit(id: row.id)
        XCTAssertEqual(manual.record?.status, .acceptedForProcessing)
        XCTAssertEqual(submitter.calls, 4)
    }

    func testStartPrunesLapsedNumbersAtLaunch() throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let (checker, _) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]), lookup: ScriptedLookup([]), clock: clock)
        pool.add(.init(number: "1563-260923-9", mode: .test, allocatedAt: clock.now.addingTimeInterval(-24 * 3600)))

        checker.start()
        checker.stop()

        let data = try Data(contentsOf: storeRoot.appendingPathComponent("Evidence/allocated-numbers.json"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("1563-260923-9"))
    }

    func testUnreadableRegisterStopsEveryAction() async throws {
        let settingsStore = try makeSettingsStoreWithUnreadableRegister()
        let checker = settingsStore.statusChecker
        let result = await checker.submit(id: UUID())
        XCTAssertEqual(result.refusal, settingsStore.evidenceStore.loadError)
        let summary = await checker.submitPending()
        XCTAssertEqual(summary.refusal, settingsStore.evidenceStore.loadError)
    }

    /// Demo (ruling R4): the local `MockEZZKService` accepts, and the Demo lookup answers
    /// processed, so nothing reaches EZZK.
    func testSettingsStoreCheckerUsesDemoServiceAndLookupInDemo() async throws {
        let settingsStore = makeSettingsStore()
        let store = settingsStore.evidenceStore
        var row = EvidenceRecord(status: .queuedForSubmission, direction: .paperToElectronic, originalName: "a",
                                 newDocumentName: "a.pdf", evidenceNumber: "1563-260924-1",
                                 fingerprintSHA256Hex: "ab", attestationXML: "<x/>", conversionTime: Date(),
                                 performingPersonName: "M", securityElementCount: 0, totalPages: 1, totalSheets: 1,
                                 ezzkMode: .demo, evidenceNumberAllocatedAt: Date())
        row.recordContainerPath = try store.storeRecordContainer(container, for: row.id)
        store.upsert(row)

        let sent = await settingsStore.statusChecker.submit(id: row.id)
        XCTAssertEqual(sent.record?.status, .acceptedForProcessing)
        let demoService = try XCTUnwrap(settingsStore.ezzkService as? MockEZZKService)
        XCTAssertEqual(demoService.submittedRecords.first?.signedRecordContainer, container)

        let verified = await settingsStore.statusChecker.verify(id: row.id)
        XCTAssertEqual(verified.record?.status, .processed)
    }

    /// Ruling R13: a Chevron7 started by Safari for a portal signature (accessory, no
    /// window) does not talk to EZZK in the background; the check starts once the app
    /// becomes a regular app.
    func testCheckerStartsOnlyInTheRegularLaunchMode() throws {
        XCTAssertTrue(EZZKStatusChecker.shouldRun(launchMode: .normal, isRegularApp: false))
        XCTAssertFalse(EZZKStatusChecker.shouldRun(launchMode: .webSigning, isRegularApp: false))
        XCTAssertTrue(EZZKStatusChecker.shouldRun(launchMode: .webSigning, isRegularApp: true))

        let clock = TestClock("2026-09-24T10:00:00Z")
        let (checker, _) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]), lookup: ScriptedLookup([]), clock: clock)
        pool.add(.init(number: "1563-260923-9", mode: .test, allocatedAt: clock.now.addingTimeInterval(-24 * 3600)))
        defer { checker.stop() }

        checker.startIfAllowed(launchMode: .webSigning, isRegularApp: false)
        XCTAssertFalse(checker.isRunning)
        XCTAssertTrue(try poolFileText().contains("1563-260923-9"), "not started, so nothing was pruned")

        checker.startIfAllowed(launchMode: .webSigning, isRegularApp: true)
        XCTAssertTrue(checker.isRunning)
        XCTAssertFalse(try poolFileText().contains("1563-260923-9"))
    }

    func testStartIsIdempotent() throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let (checker, _) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]), lookup: ScriptedLookup([]), clock: clock)
        defer { checker.stop() }
        checker.start()
        pool.add(.init(number: "1563-260923-8", mode: .test, allocatedAt: clock.now.addingTimeInterval(-24 * 3600)))

        checker.start()

        XCTAssertTrue(checker.isRunning)
        XCTAssertTrue(try poolFileText().contains("1563-260923-8"), "a second start neither prunes nor starts a second loop")
    }

    /// Ruling R15: a row written before B2 has no EZZK mode and no signed record, so no
    /// path sends or looks it up.
    func testRowsWrittenBeforeB2AreNeverSent() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([])
        let lookup = ScriptedLookup([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        let legacy = try addRow(.queuedForSubmission, number: "1563-260920-1", mode: nil, to: store, clock: clock)

        let summary = await checker.submitPending()
        XCTAssertEqual(summary.legacy, 1)
        XCTAssertEqual(summary.waiting, 0)
        XCTAssertTrue(summary.feedback.contains(EZZKStatusChecker.preB2RowMessage), summary.feedback)
        let submitted = await checker.submit(id: legacy.id)
        XCTAssertEqual(submitted.refusal, EZZKStatusChecker.preB2RowMessage)
        let verified = await checker.verify(id: legacy.id)
        XCTAssertEqual(verified.refusal, EZZKStatusChecker.preB2RowMessage)
        await checker.runOnce()

        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(lookup.calls, 0)
        XCTAssertEqual(store.record(id: legacy.id)?.status, .queuedForSubmission)
        XCTAssertEqual(store.record(id: legacy.id)?.updatedAt, legacy.updatedAt)
    }

    func testAlreadyCancelledSubmitAndResendMakeNoRequests() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let queued = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        let rejected = try addRow(.rejected, number: "1563-260924-2", to: store, clock: clock)
        let revision = store.snapshot().revision

        let pass = Task { @MainActor in
            let first = await checker.submit(id: queued.id)
            let second = await checker.resend(id: rejected.id)
            return [first.refusal, second.refusal]
        }
        pass.cancel()
        let refusals = await pass.value

        XCTAssertTrue(refusals.allSatisfy { $0 != nil })
        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(store.snapshot().revision, revision)
    }

    func testInterruptedUnknownOutcomeLookupKeepsThe105WithoutStartingASend() async throws {
        for switchMode in [false, true] {
            let clock = TestClock("2026-09-24T10:00:00Z")
            let receipt = EZZKSOAPSubmissionReceipt(messageID: "m-retry", submittedAt: clock.now)
            let submitter = ScriptedSubmitter([.success(receipt)])
            let lookup = SuspendingLookup(error: .serviceRejected(code: 105, message: "Neznáme evidenčné číslo"))
            let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
            let row = try addRow(.outcomeUnknown, number: "1563-260924-1", to: store, clock: clock)
            clock.advance(by: 5 * 60)

            let sending = Task { await checker.submit(id: row.id) }
            try await lookup.waitUntilLooking()
            if switchMode { currentMode = .demo } else { sending.cancel() }
            lookup.release()
            let result = await sending.value

            XCTAssertEqual(result.record?.status, .queuedForSubmission)
            XCTAssertEqual(submitter.calls, 0)
            XCTAssertFalse(checker.hasWorkInFlight)
            let saved = try XCTUnwrap(LocalEvidenceStore(directory: storeRoot).record(id: row.id))
            XCTAssertEqual(saved.status, .queuedForSubmission)
            XCTAssertEqual(saved.lastLookupAt, clock.now)

            currentMode = .test
            let retried = await checker.submit(id: row.id)
            XCTAssertEqual(retried.record?.status, .acceptedForProcessing)
            XCTAssertEqual(submitter.calls, 1)
            XCTAssertEqual(lookup.numbers, ["1563-260924-1"])
        }
    }

    func testSubmitPendingStopsAtCancellationOrModeSwitchAndKeepsTheFirstReceipt() async throws {
        for switchMode in [false, true] {
            let clock = TestClock("2026-09-24T10:00:00Z")
            let submitter = SuspendingSubmitter(EZZKSOAPSubmissionReceipt(messageID: "m-first", submittedAt: clock.now))
            let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
            let second = try addRow(.queuedForSubmission, number: "1563-260924-2", mode: switchMode ? .demo : .test,
                                    to: store, clock: clock)
            let first = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)

            let batch = Task { await checker.submitPending() }
            try await submitter.waitUntilSending()
            if switchMode { currentMode = .demo } else { batch.cancel() }
            submitter.release()
            let summary = await batch.value

            XCTAssertEqual(summary.accepted, 1)
            XCTAssertEqual(summary.skipped, 1)
            XCTAssertFalse(summary.isSuccess)
            XCTAssertEqual(submitter.calls, 1)
            XCTAssertEqual(store.record(id: first.id)?.submissionMessageID, "m-first")
            XCTAssertEqual(store.record(id: second.id)?.status, .queuedForSubmission)

            let resumed = await checker.submitPending()
            XCTAssertTrue(resumed.isSuccess)
            XCTAssertEqual(submitter.calls, 2)
            XCTAssertEqual(store.record(id: second.id)?.status, .acceptedForProcessing)
        }
    }

    func testPausedAutomaticSubmissionsStillAllowLookupsAndExplicitSends() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let receipt = EZZKSOAPSubmissionReceipt(messageID: "accepted", submittedAt: clock.now)
        let submitter = ScriptedSubmitter([.success(receipt), .success(receipt)])
        let lookup = ScriptedLookup([.success(.init(isProcessed: true, info: nil))])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        var accepted = try addRow(.acceptedForProcessing, number: "1563-260924-1", to: store, clock: clock)
        accepted.submittedAt = clock.now.addingTimeInterval(-600)
        store.upsert(accepted)
        let manual = try addRow(.queuedForSubmission, number: "1563-260924-2", to: store, clock: clock)
        let later = try addRow(.signed, number: "1563-260924-3", to: store, clock: clock)

        allowsAutomaticSubmission = false
        for _ in 0...EZZKStatusChecker.automaticAttemptsPerDay { await checker.runOnce() }
        XCTAssertEqual(submitter.calls, 0)
        _ = await checker.submit(id: later.id, automatic: true)
        XCTAssertEqual(submitter.calls, 0, "The watcher entry point must honor an automatic pause too.")
        XCTAssertNil(store.record(id: later.id)?.automaticSubmissionAttempts)
        XCTAssertEqual(store.record(id: accepted.id)?.status, .processed)
        _ = await checker.submit(id: manual.id)
        XCTAssertEqual(submitter.calls, 1)
        XCTAssertEqual(store.record(id: manual.id)?.status, .acceptedForProcessing)
        allowsAutomaticSubmission = true
        await checker.runOnce()
        XCTAssertEqual(store.record(id: later.id)?.status, .acceptedForProcessing)
        XCTAssertEqual(submitter.calls, 2, "paused passes must not use the daily attempt budget")
    }

    func testChangedAccountSessionStopsManualAndAutomaticPassesEvenInTheSameMode() async throws {
        for manual in [true, false] {
            let clock = TestClock("2026-09-24T10:00:00Z")
            let submitter = SuspendingSubmitter(.init(messageID: "first", submittedAt: clock.now))
            let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
            let second = try addRow(.queuedForSubmission, number: "1563-260924-2", to: store, clock: clock)
            let first = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
            let pass = Task {
                if manual { _ = await checker.submitPending() } else { await checker.runOnce() }
            }
            try await submitter.waitUntilSending()
            generation += 1
            submitter.release()
            await pass.value

            XCTAssertEqual(submitter.calls, 1)
            XCTAssertEqual(store.record(id: first.id)?.submissionMessageID, "first")
            XCTAssertEqual(store.record(id: second.id)?.status, .queuedForSubmission)
            await checker.runOnce()
            XCTAssertEqual(submitter.calls, 2)
            XCTAssertEqual(store.record(id: second.id)?.status, .acceptedForProcessing)
        }
    }

    func testInterruptedSubmissionRestartsWithALookupBeforeAnyRetry() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([.success(.init(messageID: "fresh", submittedAt: clock.now))])
        let lookup = ScriptedLookup([.failure(EZZKError.serviceRejected(code: 105, message: "absent"))])
        let (_, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        XCTAssertTrue(store.prepareSubmission(row, at: clock.now))

        let reopened = LocalEvidenceStore(directory: storeRoot)
        let checker = EZZKStatusChecker(evidenceStore: reopened, numberPool: pool,
            currentSession: { .init(mode: .test, generation: 1) },
            makeCoordinator: { _ in EZZKSubmissionCoordinator(submitter: submitter, lookup: lookup, now: { clock.now }) },
            now: { clock.now })
        XCTAssertEqual(reopened.record(id: row.id)?.status, .outcomeUnknown)
        await checker.runOnce()
        _ = await checker.submit(id: row.id)
        XCTAssertEqual(lookup.calls, 0)
        XCTAssertEqual(submitter.calls, 0)

        clock.advance(by: 5 * 60)
        await checker.runOnce()
        XCTAssertEqual(lookup.calls, 1)
        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(reopened.record(id: row.id)?.status, .queuedForSubmission)
        _ = await checker.submit(id: row.id)
        XCTAssertEqual(submitter.calls, 1)
        XCTAssertEqual(reopened.record(id: row.id)?.submissionMessageID, "fresh")
    }

    func testStaleStoreCannotReplayOrReplaceAnotherStoresSubmission() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([])
        let (stale, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        let other = LocalEvidenceStore(directory: storeRoot)
        XCTAssertTrue(other.prepareSubmission(row, at: clock.now))

        let result = await stale.submit(id: row.id)
        XCTAssertNotNil(result.refusal)
        XCTAssertEqual(submitter.calls, 0)
        XCTAssertFalse(store.upsert(row))
        XCTAssertFalse(stale.delete(id: row.id))
        XCTAssertEqual(store.record(id: row.id)?.status, .queuedForSubmission)
        XCTAssertEqual(LocalEvidenceStore(directory: storeRoot).record(id: row.id)?.status, .outcomeUnknown)
    }

    func testMissingRegisterBlocksSubmissionWithoutChangingTheQueuedRow() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([.success(.init(messageID: "fresh", submittedAt: clock.now))])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        let folder = storeRoot.appendingPathComponent("Evidence")
        let moved = storeRoot.appendingPathComponent("temporarily-unavailable")
        try FileManager.default.moveItem(at: folder, to: moved)
        // Keep the signed input readable while making the register unavailable.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: moved.appendingPathComponent("records"),
                                         to: folder.appendingPathComponent("records"))
        let result = await checker.submit(id: row.id)
        XCTAssertNotNil(result.refusal)
        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(store.record(id: row.id)?.status, .queuedForSubmission)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: moved, to: folder)

        let reopened = LocalEvidenceStore(directory: storeRoot)
        XCTAssertEqual(reopened.record(id: row.id)?.status, .queuedForSubmission)
    }

    func testDeletionRetiresMatchingNumbersOnlyInTheRecordedModeUnlessItIsUnknown() throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let number = "1563-260924-5"
        let modes: [AppSettings.EZZKMode] = [.test, .production, .demo]
        for rowMode: AppSettings.EZZKMode? in [.test, .production, .demo, nil] {
            let (checker, store) = makeChecker(mode: .demo, submitter: ScriptedSubmitter([]),
                                               lookup: ScriptedLookup([]), clock: clock)
            for mode in modes {
                pool.add(.init(number: number, mode: mode, allocatedAt: clock.now))
            }
            let row = try addRow(.recordUnsigned, number: number, mode: rowMode, to: store, clock: clock)

            XCTAssertTrue(checker.delete(id: row.id))

            let reopened = EvidenceNumberPool(directory: storeRoot)
            for mode in modes {
                let remaining = reopened.reusable(mode: mode, at: clock.now, excluding: [])
                XCTAssertEqual(remaining?.number, rowMode == nil || rowMode == mode ? nil : number)
            }
        }
    }

    func testFailedPoolWritePreservesTheRowAndReportsTheDeletionFailure() throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let (checker, store) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]),
                                           lookup: ScriptedLookup([]), clock: clock)
        let number = "1563-260924-5"
        pool.add(.init(number: number, mode: .test, allocatedAt: clock.now))
        let row = try addRow(.recordUnsigned, number: number, to: store, clock: clock)
        let file = storeRoot.appendingPathComponent("Evidence/allocated-numbers.json")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }

        XCTAssertFalse(checker.delete(id: row.id))
        XCTAssertEqual(checker.deletionFailureMessage, try XCTUnwrap(pool.loadError))
        XCTAssertNotNil(store.record(id: row.id))
        let reopened = LocalEvidenceStore(directory: storeRoot)
        XCTAssertNotNil(reopened.record(id: row.id))
        let used = EvidenceRecord.usedEvidenceNumbers(in: reopened.records, mode: .test)
        XCTAssertNil(EvidenceNumberPool(directory: storeRoot).reusable(mode: .test, at: clock.now, excluding: used))
    }

    func testContendedDeleteRetiresTheNumberBeforeTryingToRemoveTheRow() throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let (checker, store) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]),
                                           lookup: ScriptedLookup([]), clock: clock)
        let number = "1563-260924-5"
        pool.add(.init(number: number, mode: .test, allocatedAt: clock.now))
        let row = try addRow(.recordUnsigned, number: number, to: store, clock: clock)
        let lock = open(storeRoot.appendingPathComponent("Evidence").path,
                        O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(lock, 0)
        defer { if lock >= 0 { close(lock) } }

        XCTAssertFalse(checker.delete(id: row.id))
        XCTAssertNotNil(store.loadError)
        XCTAssertNotNil(LocalEvidenceStore(directory: storeRoot).record(id: row.id))
        XCTAssertNil(EvidenceNumberPool(directory: storeRoot).reusable(mode: .test, at: clock.now, excluding: []))
    }

    func testStaleDeleteDoesNotOverwriteANewerStoresPool() throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let (checker, store) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]),
                                           lookup: ScriptedLookup([]), clock: clock)
        let row = try addRow(.recordUnsigned, number: "1563-260924-5", to: store, clock: clock)
        XCTAssertTrue(LocalEvidenceStore(directory: storeRoot).upsert(row))
        let freshNumber = "1563-260924-6"
        EvidenceNumberPool(directory: storeRoot).add(.init(number: freshNumber, mode: .test, allocatedAt: clock.now))

        XCTAssertFalse(checker.delete(id: row.id))
        XCTAssertNotNil(store.loadError)
        XCTAssertNotNil(LocalEvidenceStore(directory: storeRoot).record(id: row.id))
        let reopened = EvidenceNumberPool(directory: storeRoot)
        XCTAssertEqual(reopened.reusable(mode: .test, at: clock.now, excluding: [])?.number, freshNumber)
    }

    func testContendedReceiptWriteLeavesUnknownAndReportsTheAcceptedResponse() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = SuspendingSubmitter(.init(messageID: "accepted", submittedAt: clock.now))
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        let task = Task { await checker.submit(id: row.id) }
        try await submitter.waitUntilSending()
        let directory = open(storeRoot.appendingPathComponent("Evidence").path,
                             O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(directory, 0)
        defer { if directory >= 0 { close(directory) } }
        submitter.release()
        let result = await task.value

        XCTAssertTrue(result.refusal?.contains("EZZK potvrdilo prijatie") == true)
        XCTAssertEqual(store.record(id: row.id)?.status, .outcomeUnknown)
        XCTAssertEqual(LocalEvidenceStore(directory: storeRoot).record(id: row.id)?.status, .outcomeUnknown)
        XCTAssertEqual(submitter.calls, 1)
    }

    func testExplicitResendPersistsUnknownBeforeTransportAndReceiptAfterwards() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = SuspendingSubmitter(.init(messageID: "accepted", submittedAt: clock.now))
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let row = try addRow(.rejected, number: "1563-260924-1", to: store, clock: clock)
        let send = Task { await checker.resend(id: row.id) }
        try await submitter.waitUntilSending()
        let interrupted = LocalEvidenceStore(directory: storeRoot)
        XCTAssertEqual(interrupted.record(id: row.id)?.status, .outcomeUnknown)
        submitter.release()
        _ = await send.value
        XCTAssertEqual(LocalEvidenceStore(directory: storeRoot).record(id: row.id)?.submissionMessageID, "accepted")
    }

    func testAlreadyCancelledPassLeavesTheQueueUntouched() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        let queued = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
        let revision = store.snapshot().revision

        // This test holds the main actor until the await, so the pass starts cancelled.
        let pass = Task { @MainActor in await checker.runOnce() }
        pass.cancel()
        await pass.value

        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(store.snapshot().revision, revision)
        XCTAssertEqual(store.record(id: queued.id)?.status, .queuedForSubmission)
        XCTAssertFalse(checker.hasWorkInFlight)
    }

    func testCancelledPassPersistsInFlightReceiptOrUnknownOutcomeWithoutReplaying() async throws {
        for honorsCancellation in [false, true] {
            let clock = TestClock("2026-09-24T10:00:00Z")
            let receipt = EZZKSOAPSubmissionReceipt(messageID: "m-first", submittedAt: clock.now)
            let submitter = SuspendingSubmitter(receipt, honorsCancellation: honorsCancellation)
            let lookup = ScriptedLookup([.success(EZZKRecordLookup(isProcessed: true, info: nil))])
            let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
            let second = try addRow(.queuedForSubmission, number: "1563-260924-2", to: store, clock: clock)
            let first = try addRow(.queuedForSubmission, number: "1563-260924-1", to: store, clock: clock)
            let revision = store.snapshot().revision

            let pass = Task { await checker.runOnce() }
            try await submitter.waitUntilSending()
            XCTAssertTrue(checker.isBusy(first.id))
            pass.cancel()
            submitter.release()
            await pass.value

            XCTAssertEqual(submitter.calls, 1)
            XCTAssertFalse(checker.hasWorkInFlight)
            XCTAssertEqual(store.snapshot().revision, revision + 2, "one checkpoint and one final result")
            let reloaded = LocalEvidenceStore(directory: storeRoot)
            let saved = try XCTUnwrap(reloaded.record(id: first.id))
            XCTAssertEqual(saved.status, honorsCancellation ? .outcomeUnknown : .acceptedForProcessing)
            XCTAssertEqual(saved.automaticSubmissionAttempts, [clock.now])
            XCTAssertEqual(saved.submissionMessageID, honorsCancellation ? nil : "m-first")
            XCTAssertEqual(reloaded.record(id: second.id)?.status, .queuedForSubmission)

            // Isolate the first row's recovery. Either outcome requires a lookup, never a replay.
            XCTAssertTrue(checker.hold(second.id))
            defer { checker.release(second.id) }
            clock.advance(by: 5 * 60)
            await checker.runOnce()
            XCTAssertEqual(lookup.numbers, ["1563-260924-1"])
            XCTAssertEqual(store.record(id: first.id)?.status, .processed)
            XCTAssertEqual(submitter.calls, 1)
        }
    }

    func testCancellingAPeriodicPassPersistsItsLookupButStartsNoFurtherSubmissions() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let lookup = SuspendingLookup(EZZKRecordLookup(isProcessed: true, info: nil))
        let receipt = EZZKSOAPSubmissionReceipt(messageID: "m-next", submittedAt: clock.now)
        let submitter = ScriptedSubmitter([.success(receipt)])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        let queued = try addRow(.queuedForSubmission, number: "1563-260924-2", to: store, clock: clock)
        var accepted = try addRow(.acceptedForProcessing, number: "1563-260924-1", to: store, clock: clock)
        accepted.submittedAt = clock.now.addingTimeInterval(-10 * 60)
        store.upsert(accepted)

        let pass = Task { await checker.runOnce() }
        try await lookup.waitUntilLooking()
        pass.cancel()
        lookup.release()
        await pass.value

        XCTAssertEqual(store.record(id: accepted.id)?.status, .processed)
        XCTAssertFalse(checker.hasWorkInFlight)
        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(store.record(id: queued.id)?.status, .queuedForSubmission)

        await checker.runOnce()
        XCTAssertEqual(submitter.calls, 1)
        XCTAssertEqual(store.record(id: queued.id)?.status, .acceptedForProcessing)
    }

    func testManualVerificationDuringAPeriodicPassDefersTheNextAutomaticLookup() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let lookup = SuspendingLookup(EZZKRecordLookup(isProcessed: false, info: nil))
        let (checker, store) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]), lookup: lookup, clock: clock)
        var second = try addRow(.acceptedForProcessing, number: "1563-260924-2", to: store, clock: clock)
        second.submittedAt = clock.now
        store.upsert(second)
        var first = try addRow(.acceptedForProcessing, number: "1563-260924-1", to: store, clock: clock)
        first.submittedAt = clock.now
        store.upsert(first)
        clock.advance(by: 10 * 60)

        let pass = Task { await checker.runOnce() }
        try await lookup.waitUntilLooking()
        let manual = await checker.verify(id: second.id)
        lookup.release()
        await pass.value

        XCTAssertEqual(manual.record?.lastLookupAt, clock.now)
        XCTAssertEqual(lookup.numbers, ["1563-260924-1", "1563-260924-2"])
        clock.advance(by: 60 * 60)
        await checker.runOnce()
        XCTAssertEqual(lookup.numbers, ["1563-260924-1", "1563-260924-2", "1563-260924-1", "1563-260924-2"])
    }

    /// Switching the EZZK mode while a pass waits on a lookup: the rest of the pass sends
    /// none of the old mode's rows but still looks its rows up, and every coordinator
    /// targeted the row's own mode.
    func testModeSwitchDuringAPassStopsSendsButNotLookups() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let lookup = SuspendingLookup(EZZKRecordLookup(isProcessed: true, info: nil))
        let submitter = ScriptedSubmitter([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: lookup, clock: clock)
        _ = try addRow(.queuedForSubmission, number: "1563-260924-3", to: store, clock: clock)
        var second = try addRow(.acceptedForProcessing, number: "1563-260924-2", to: store, clock: clock)
        second.submittedAt = clock.now.addingTimeInterval(-10 * 60)
        store.upsert(second)
        var first = try addRow(.acceptedForProcessing, number: "1563-260924-1", to: store, clock: clock)
        first.submittedAt = clock.now.addingTimeInterval(-10 * 60)
        store.upsert(first)
        XCTAssertEqual(store.records.first?.id, first.id, "the pass starts with the row whose lookup waits")

        let pass = Task { await checker.runOnce() }
        try await lookup.waitUntilLooking()
        currentMode = .demo
        lookup.release()
        await pass.value

        XCTAssertEqual(lookup.numbers, ["1563-260924-1", "1563-260924-2"], "lookups go on after the switch")
        XCTAssertEqual(submitter.calls, 0, "no send after the switch")
        XCTAssertEqual(store.record(id: second.id)?.status, .processed)
        XCTAssertEqual(Set(coordinatorModes), [.test], "every coordinator targets the row's own mode")
    }

    /// A row the advocate deletes while it is being sent is not brought back, but the
    /// number EZZK consumed is still dropped from the pool.
    func testDeletedRowStillReleasesItsConsumedNumber() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = SuspendingSubmitter(EZZKSOAPSubmissionReceipt(messageID: "m-9", submittedAt: clock.now))
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        pool.add(.init(number: "1563-260924-9", mode: .test, allocatedAt: clock.now))
        let row = try addRow(.queuedForSubmission, number: "1563-260924-9", to: store, clock: clock)

        let sending = Task { await checker.submit(id: row.id) }
        try await submitter.waitUntilSending()
        store.delete(id: row.id)
        submitter.release()
        _ = await sending.value

        XCTAssertNil(store.record(id: row.id))
        XCTAssertNil(pool.reusable(mode: .test, at: clock.now, excluding: []))
    }

    /// ZaKo holds its row while it signs the record: no path touches it. Once released, a
    /// `.signed` row still without a record container is a crash orphan, and the check
    /// marks it unsigned exactly as it treats any row without a signed record.
    func testHeldRowIsLeftAloneAndAnOrphanBecomesUnsignedAfterRelease() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        var row = try addRow(.signed, number: "1563-260924-4", to: store, clock: clock)
        row.recordContainerPath = nil
        store.upsert(row)

        checker.hold(row.id)
        await checker.runOnce()
        let manual = await checker.submit(id: row.id)

        XCTAssertEqual(store.record(id: row.id)?.status, .signed)
        XCTAssertEqual(manual.refusal, EZZKStatusChecker.rowBusyMessage)

        checker.release(row.id)
        await checker.runOnce()

        XCTAssertEqual(store.record(id: row.id)?.status, .recordUnsigned)
        XCTAssertEqual(submitter.calls, 0)
    }

    /// A deleted row's number is never offered again: the pool forgets it with the row.
    func testDeletingARowDropsItsNumberFromThePool() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let (checker, store) = makeChecker(mode: .test, submitter: ScriptedSubmitter([]),
                                           lookup: ScriptedLookup([]), clock: clock)
        pool.add(.init(number: "1563-260924-5", mode: .test, allocatedAt: clock.now))
        let row = try addRow(.recordUnsigned, number: "1563-260924-5", to: store, clock: clock)
        let changes = checker.changeCount

        checker.delete(id: row.id)

        XCTAssertNil(store.record(id: row.id))
        XCTAssertNil(pool.reusable(mode: .test, at: clock.now, excluding: []))
        XCTAssertGreaterThan(checker.changeCount, changes)
    }

    /// Review focus 4: a row ZaKo still signs cannot be deleted, so the later write cannot
    /// bring it back.
    func testDeletingAHeldRowIsRefused() {
        let settingsStore = makeSettingsStore()
        let row = EvidenceRecord(status: .signed, direction: .paperToElectronic,
                                 originalName: "Zmluva", newDocumentName: "Zmluva.pdf",
                                 evidenceNumber: "260924-H", fingerprintSHA256Hex: "ab", attestationXML: "<x/>",
                                 conversionTime: Date(), performingPersonName: "JUDr. Test Testovací",
                                 securityElementCount: 0, totalPages: 1, totalSheets: 1, ezzkMode: .test,
                                 evidenceNumberAllocatedAt: Date())
        settingsStore.evidenceStore.upsert(row)
        XCTAssertTrue(settingsStore.statusChecker.hold(row.id))

        XCTAssertFalse(settingsStore.statusChecker.delete(id: row.id))
        XCTAssertNotNil(settingsStore.evidenceStore.record(id: row.id))

        settingsStore.statusChecker.release(row.id)
        XCTAssertTrue(settingsStore.statusChecker.delete(id: row.id))
        XCTAssertNil(settingsStore.evidenceStore.record(id: row.id))
    }

    /// "Odoslať znova" sends a record EZZK refused at submission through the coordinator;
    /// the periodic check and "Odoslať" never resend a rejected row.
    func testRejectedRowIsResentOnlyByHand() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let receipt = EZZKSOAPSubmissionReceipt(messageID: "m-7", submittedAt: clock.now)
        let submitter = ScriptedSubmitter([.success(receipt)])
        let (checker, store) = makeChecker(mode: .test, submitter: submitter, lookup: ScriptedLookup([]), clock: clock)
        pool.add(.init(number: "1563-260924-6", mode: .test, allocatedAt: clock.now))
        var row = try addRow(.rejected, number: "1563-260924-6", to: store, clock: clock)
        row.ezzkResultCode = 203
        row.ezzkResultDescription = "Neplatný podpis záznamu"
        store.upsert(row)

        await checker.runOnce()
        let summary = await checker.submitPending()
        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(summary.feedback, "Žiadny záznam nečaká na odoslanie.")

        let result = await checker.resend(id: row.id)

        XCTAssertEqual(submitter.calls, 1)
        XCTAssertEqual(result.record?.status, .acceptedForProcessing)
        XCTAssertEqual(store.record(id: row.id)?.submissionMessageID, "m-7")
        XCTAssertNil(pool.reusable(mode: .test, at: clock.now, excluding: []))
    }

    /// Production submission is still refused (B3), so production rows are neither sent
    /// nor counted as waiting; they carry the production reason.
    func testProductionRowsAreNeverSentWhileProductionIsRefused() async throws {
        let clock = TestClock("2026-09-24T10:00:00Z")
        let submitter = ScriptedSubmitter([])
        let lookup = ScriptedLookup([])
        let (checker, store) = makeChecker(mode: .production, submitter: submitter, lookup: lookup, clock: clock)
        let row = try addRow(.queuedForSubmission, number: "1563-260924-1", mode: .production, to: store, clock: clock)

        await checker.runOnce()
        let summary = await checker.submitPending()
        let manual = await checker.submit(id: row.id)

        XCTAssertEqual(submitter.calls, 0)
        XCTAssertEqual(lookup.calls, 0)
        XCTAssertEqual(summary.production, 1)
        XCTAssertEqual(summary.waiting, 0)
        let reason = try XCTUnwrap(EZZKError.submissionUnavailable.errorDescription)
        XCTAssertTrue(summary.feedback.contains(reason), summary.feedback)
        XCTAssertEqual(manual.refusal, reason)
        XCTAssertEqual(store.record(id: row.id)?.updatedAt, row.updatedAt)
    }

    // MARK: - Fixtures

    private var storeRoot: URL!
    private var pool: EvidenceNumberPool!
    /// The controller's mode as the checker sees it; tests switch it mid-pass.
    private var currentMode: AppSettings.EZZKMode = .test
    private var generation: UInt64 = 0
    private var allowsAutomaticSubmission = true
    /// The mode of every coordinator the checker built, in order.
    private var coordinatorModes: [AppSettings.EZZKMode] = []

    private func makeChecker(mode: AppSettings.EZZKMode, submitter: any EZZKSubmissionTransport,
                             lookup: any EZZKRecordLookingUp,
                             clock: TestClock,
                             sendsInProduction: Bool = false,
                             directory: URL? = nil) -> (EZZKStatusChecker, LocalEvidenceStore) {
        storeRoot = directory ?? makeTemporaryDirectory("submission-flow")
        let store = LocalEvidenceStore(directory: storeRoot)
        pool = EvidenceNumberPool(directory: storeRoot)
        currentMode = mode
        coordinatorModes = []
        let now: @Sendable () -> Date = { clock.now }
        let checker = EZZKStatusChecker(
            evidenceStore: store,
            numberPool: pool,
            currentSession: { [unowned self] in
                .init(mode: currentMode, generation: generation, allowsAutomaticSubmission: allowsAutomaticSubmission)
            },
            makeCoordinator: { [unowned self] rowMode in
                self.coordinatorModes.append(rowMode)
                return EZZKSubmissionCoordinator(submitter: submitter, lookup: lookup, now: now)
            },
            now: now,
            sendsInProduction: sendsInProduction)
        return (checker, store)
    }

    private func poolFileText() throws -> String {
        let data = try Data(contentsOf: storeRoot.appendingPathComponent("Evidence/allocated-numbers.json"))
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    private func addRow(_ status: EvidenceRecord.Status, number: String?,
                        mode: AppSettings.EZZKMode? = .test,
                        to store: LocalEvidenceStore, clock: TestClock) throws -> EvidenceRecord {
        var row = EvidenceRecord(createdAt: clock.now, status: status, direction: .paperToElectronic,
                                 originalName: "Zmluva", newDocumentName: "Zmluva.pdf",
                                 evidenceNumber: number, fingerprintSHA256Hex: "ab", attestationXML: "<x/>",
                                 conversionTime: clock.now, performingPersonName: "JUDr. Test Testovací",
                                 securityElementCount: 0, totalPages: 1, totalSheets: 1,
                                 ezzkMode: mode, evidenceNumberAllocatedAt: clock.now)
        row.recordContainerPath = try store.storeRecordContainer(container, for: row.id)
        store.upsert(row)
        return row
    }
}

/// A clock tests move by hand.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ iso: String) {
        current = ISO8601DateFormatter().date(from: iso)!
    }

    var now: Date { lock.withLock { current } }

    func advance(by interval: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(interval) }
    }
}

/// Answers each submission with the next scripted result and counts the calls.
private final class ScriptedSubmitter: EZZKSubmissionTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<EZZKSOAPSubmissionReceipt, Error>]
    private var count = 0

    init(_ results: [Result<EZZKSOAPSubmissionReceipt, Error>]) {
        self.results = results
    }

    var calls: Int { lock.withLock { count } }

    func submit(_ envelope: ConversionRecordEnvelope) async throws -> EZZKSOAPSubmissionReceipt {
        let next: Result<EZZKSOAPSubmissionReceipt, Error> = lock.withLock {
            count += 1
            return results.isEmpty ? .failure(EZZKError.networkFailure("no scripted reply")) : results.removeFirst()
        }
        return try next.get()
    }
}

/// Only the first send waits, so an accidental replay fails the call count instead of hanging.
private final class SuspendingSubmitter: EZZKSubmissionTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let receipt: EZZKSOAPSubmissionReceipt
    private let honorsCancellation: Bool
    private var waiting: CheckedContinuation<Void, Never>?
    private var count = 0

    init(_ receipt: EZZKSOAPSubmissionReceipt, honorsCancellation: Bool = false) {
        self.receipt = receipt
        self.honorsCancellation = honorsCancellation
    }

    var calls: Int { lock.withLock { count } }

    func submit(_ envelope: ConversionRecordEnvelope) async throws -> EZZKSOAPSubmissionReceipt {
        let first = lock.withLock {
            count += 1
            return count == 1
        }
        if first {
            await withCheckedContinuation { continuation in
                lock.withLock { waiting = continuation }
            }
        }
        if honorsCancellation { try Task.checkCancellation() }
        return receipt
    }

    func waitUntilSending() async throws {
        for _ in 0..<1000 {
            if lock.withLock({ waiting != nil }) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("the submission never started")
    }

    func release() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume()
    }
}

/// Answers each lookup with the next scripted result and records the numbers asked for.
private final class ScriptedLookup: EZZKRecordLookingUp, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<EZZKRecordLookup, Error>]
    private var asked: [String] = []

    init(_ results: [Result<EZZKRecordLookup, Error>]) {
        self.results = results
    }

    var calls: Int { lock.withLock { asked.count } }
    var numbers: [String] { lock.withLock { asked } }

    func publicRecord(evidenceNumber: String, executionTime: Date?) async throws -> EZZKRecordLookup {
        let next: Result<EZZKRecordLookup, Error> = lock.withLock {
            asked.append(evidenceNumber)
            // The last scripted reply repeats, so a test states only what differs.
            guard let first = results.first else { return .failure(EZZKError.networkFailure("no scripted reply")) }
            if results.count > 1 { results.removeFirst() }
            return first
        }
        return try next.get()
    }
}

/// Holds the first lookup until the test releases it; later lookups answer at once.
private final class SuspendingLookup: EZZKRecordLookingUp, @unchecked Sendable {
    private let lock = NSLock()
    private let answer: Result<EZZKRecordLookup, EZZKError>
    private var waiting: CheckedContinuation<Void, Never>?
    private var held = false
    private var asked: [String] = []

    init(_ answer: EZZKRecordLookup) {
        self.answer = .success(answer)
    }

    init(error: EZZKError) {
        answer = .failure(error)
    }

    var numbers: [String] { lock.withLock { asked } }

    func publicRecord(evidenceNumber: String, executionTime: Date?) async throws -> EZZKRecordLookup {
        let hold: Bool = lock.withLock {
            asked.append(evidenceNumber)
            defer { held = true }
            return !held
        }
        if hold {
            await withCheckedContinuation { continuation in
                lock.withLock { waiting = continuation }
            }
        }
        return try answer.get()
    }

    func waitUntilLooking() async throws {
        for _ in 0..<1000 {
            if lock.withLock({ waiting != nil }) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("the lookup never started")
    }

    func release() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume()
    }
}
