// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Darwin
import Foundation

/// A conversion under the order of 1. 1. 2027 (`ZakoRegime.recordFirst`) whose record is
/// signed and registered but whose client container is not signed yet. Everything the rest of
/// the conversion needs is kept as it was when the record was signed, so a resume never reads
/// a new server time, allocates a number or renders the record again.
struct RecordFirstPending: Codable, Equatable, Sendable {
    enum Stage: String, Codable, Equatable, Sendable {
        /// The record is sent (or waiting to be sent) and EZZK has not reported it processed.
        case awaitingEZZK
        /// EZZK processed the record; the PDF/A and the clause are signed next.
        case signingClientContainer
    }

    let recordID: UUID
    var stage: Stage
    /// When the record was signed: the background watcher's schedule counts from here.
    var recordSignedAt = Date()
    /// The conversion's direction: the row and the client signature follow it.
    let direction: ConversionDirection
    /// E→E: the SHA-256 of the original's documents in order, as the record names them; a
    /// resume refuses when they changed. Nil for P→E.
    let originalFingerprints: [Data]?
    let mode: AppSettings.EZZKMode
    let evidenceNumber: String
    let conversionTime: Date
    let finalPDF: Data
    let fingerprint: String
    let containerDocumentName: String
    let containerFiles: [ASiCEPackager.Entry]
    let directory: URL
    let stampsSignatures: Bool
    let timestampServers: [String]?
    let tsaURL: String?
    /// The form as it was signed into the record: the clause must say the same.
    let attestation: AttestationData
    /// The client output chosen when the conversion started; a resume never reads the setting.
    let clientOutput: AppSettings.ZakoClientOutput
    /// One PDF: the clause pages and XDC rendered and checked before the record was signed.
    let appendedClause: AppendedClause?
    /// One PDF: the delivered file's name, fixed before the clause and the record named it.
    let fixedTarget: URL?
    /// The client signature's authorities, the same as the record's.
    let clientTimestampServers: [String]?
    let clientTSAURL: String?

    /// The authority the client signature really asks. A conversion stored by an earlier version
    /// may name BOSA; every ZaKo signature asks Sectigo now. Nil in Demo without a timestamp.
    var clientTimestampURL: String? {
        clientTSAURL == nil && clientTimestampServers == nil ? nil : TimestampAuthority.zakoURL
    }
}

/// What happened when ZaKo was asked to open a stored record-first conversion.
enum PendingOpenResult: Equatable {
    case opened
    /// Another document is open past intake; opening would discard it.
    case needsDiscardConfirmation
    /// ZaKo is authorizing or reading the card.
    case busy
    /// The conversion was finished, rejected or deleted meanwhile.
    case missing
}

/// EZZK has already processed the record, even if the client signature is unconfirmed.
struct RecordFirstClientSignatureError: LocalizedError, Equatable {
    let errorDescription: String?

    init(_ error: Error) {
        let context = "Záznam o konverzii zostáva v EZZK."
        if (error as? SigningError) == .signatureOutcomeUnknown {
            errorDescription = context + " Podpis dokumentu pre klienta sa nepodarilo potvrdiť. Podpis neopakujte, kým neoveríte výsledok."
            return
        }
        let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = detail.isEmpty || detail.hasSuffix(".") ? detail : detail + "."
        errorDescription = (sentence.isEmpty ? "" : sentence + " ") + context
            + " Kliknite znova na Dokončiť konverziu, alebo začnite novú konverziu."
    }
}

extension ZakoSessionStore {
    static let recordFirstMobileMessage = "Od 1. 1. 2027 sa najprv podpisuje záznam o konverzii, a ten mobil podpísať nevie. Autorizujte kartou."
    static let recordFirstModeChangedMessage = "Táto konverzia začala v inom režime EZZK. Prepnite späť alebo začnite konverziu znova."
    static let recordFirstOriginalChangedMessage = "Pôvodný dokument alebo poradie jeho súborov sa od podpisu záznamu zmenili. Dokončite konverziu s pôvodným stavom alebo začnite novú."
    static let recordFirstFormChangedMessage = "Údaje konverzie sa zmenili po podpise záznamu o konverzii. Doložka musí zodpovedať podpísanému záznamu: vráťte zmeny alebo začnite konverziu znova."
    static let recordFirstSentInBackgroundMessage = "Záznam o konverzii je podpísaný a odoslaný do EZZK. Chevron7 overuje na pozadí, či ho EZZK spracovalo, a dá vám vedieť. Medzitým môžete pracovať ďalej; doložku s dokumentom pre klienta potom podpíšete tlačidlom Dokončiť konverziu."
    static let recordFirstNotSentMessage = "Záznam o konverzii je podpísaný, ale do EZZK sa ešte nedostal. Odošlite ho tlačidlom Odoslať do EZZK; Chevron7 ho potom overuje na pozadí a dá vám vedieť, keď ho EZZK spracuje. Medzitým môžete pracovať ďalej."
    static let recordFirstCleanupFailedMessage = "Pomocný súbor čakajúcej konverzie sa nepodarilo odstrániť. Uložený výstup znova nepodpisujte."
    static let recordFirstPersistFailedMessage = "Čakajúcu konverziu sa nepodarilo uložiť na disk. Chevron7 ju drží, kým beží: dokončite ju pred ukončením aplikácie."
    static let recordFirstSinglePDFPrefixChangedMessage = "Podpísaný PDF nezačína nezmenenou konvertovanou listinou, ktorej odtlačok obsahuje doložka, preto sa neuložil. Záznam o konverzii zostáva v EZZK; kliknite znova na Dokončiť konverziu a dokument sa podpíše znova."
    static let recordFirstSinglePDFIncompleteMessage = "Uložená konverzia nemá pripravenú doložku pre jeden PDF, preto ju nemožno dokončiť. Začnite konverziu znova."
    static let recordFirstRowMismatchMessage = "Riadok Registra konverzií nezodpovedá podpísanému záznamu, preto sa nezapísal. Začnite konverziu znova."
    static let recordFirstMissingRowMessage = "Záznam tejto konverzie sa v Registri konverzií nenašiel, preto ju nemožno dokončiť. Začnite konverziu znova."

    static func recordFirstRejectedMessage(code: Int?, description: String?) -> String {
        let detail = [code.map { "kód \($0)" }, description].compactMap { $0 }.joined(separator: ": ")
        return "EZZK záznam o konverzii odmietlo\(detail.isEmpty ? "" : " (\(detail))"). Doložka sa preto nevytvorí a klient nedostane nič; skontrolujte údaje a začnite konverziu znova."
    }

    /// Signs the record first, registers and sends it, waits until EZZK has processed it, and
    /// only then signs the clause and the PDF/A for the client (§ 36 ods. 3 zákona č.
    /// 305/2013 Z. z. from 1. 1. 2027). A failed record signature leaves no row and keeps the
    /// number in the pool for the next attempt. The caller builds the `.signed` register row
    /// (`makeRow`, with `pending.recordID` as its id), which is asked for only once the record
    /// is signed; a row that cannot be built leaves no row and keeps the number as well.
    func startRecordFirst(_ pending: RecordFirstPending, recordDelivery: ZakoRecordDelivery,
                          identityID: String, makeRow: () throws -> EvidenceRecord) async throws {
        analysisProgressText = "Podpisujem záznam o konverzii…"
        let signedRecord = try await middlewareInput.during(asksEIDForBOK) {
            try await signingProvider.sign(SigningRequest(
                pdfData: recordDelivery.recordXDCF,
                identityID: identityID,
                includeTimestamp: pending.stampsSignatures,
                tsaURL: pending.tsaURL,
                pin: signingPIN.isEmpty ? nil : signingPIN,
                filename: recordDelivery.entryName,
                timestampServers: pending.timestampServers,
                signsAsRecordContainer: true))
        }
        guard let asic = signedRecord.asicData else {
            throw SigningError.signingFailed("Podpis záznamu nevrátil kontajner ASiC-E.")
        }
        let recordCheck = ASiCEContainerVerifier().verify(asic)
        guard recordCheck.isValid else {
            throw ComplianceValidationError(domain: "Kontajner záznamu o konverzii", issues: recordCheck.issues)
        }

        var record = try makeRow()
        do {
            guard record.id == pending.recordID, record.status == .signed else {
                throw SigningError.signingFailed(Self.recordFirstRowMismatchMessage)
            }
            // Held from the first write until the send, so the periodic check cannot send it twice.
            let held = settingsStore.statusChecker.hold(record.id)
            defer { if held { settingsStore.statusChecker.release(record.id) } }
            let path = try evidenceStore.storeRecordContainer(asic, for: record.id)
            record.recordContainerPath = path
            // The signed file carries this number even if the register cannot save its row.
            evidenceNumberPool.remove(pending.evidenceNumber, mode: pending.mode)
            guard evidenceStore.upsert(record) else {
                let reason = evidenceStore.loadError ?? "Zmenu sa nepodarilo uložiť do registra konverzií."
                lastError = "Podpísaný záznam sa neodoslal. Je uložený v priečinku aplikácie ako Evidence/\(path). \(reason)"
                return
            }
        } catch {
            // No row is written: the validation evidence `makeRow` stored beside it goes too.
            if let path = record.validationEvidencePath {
                evidenceStore.removeValidationEvidence(at: path)
            }
            throw error
        }
        // The details signed into the record become the active profile.
        saveProfileFromForm()
        // Stored only once its row exists, so the background watcher never sees it without one.
        var stored = pending
        stored.recordSignedAt = Date()
        attachRecordFirstPending(stored)
        submissionStatus = .signed
        // Sends the `.signed` row, then asks EZZK once; the rest of the wait is the watcher's.
        try await continueRecordFirst()
    }

    /// Keeps the conversion in `RecordFirstPendingStore` and works on it in this session.
    func attachRecordFirstPending(_ pending: RecordFirstPending) {
        do {
            try settingsStore.recordFirstPendingStore.save(pending)
            recordFirstPersistWarning = nil
        } catch {
            recordFirstPersistWarning = Self.recordFirstPersistFailedMessage
        }
        attachedPendingID = pending.recordID
    }

    /// Forgets the conversion in this session only; the store and the watcher keep it.
    func detachRecordFirstPending() {
        attachedPendingID = nil
        isLoadedPendingConversion = false
        recordFirstPersistWarning = nil
    }

    /// The conversion is finished or cannot be finished any more: removed from the store too.
    @discardableResult
    func discardRecordFirstPending() -> Bool {
        defer { detachRecordFirstPending() }
        guard let id = attachedPendingID else { return true }
        return settingsStore.recordFirstPendingStore.remove(id: id)
    }

    /// Waiting for EZZK in the background: ZaKo shows the done step and the advocate can work on.
    var awaitsEZZKInBackground: Bool {
        step == .done && recordFirstPending?.stage == .awaitingEZZK
    }

    /// The register row's id while ZaKo is authorizing it, so the watcher leaves it alone.
    var recordFirstBusyID: UUID? {
        isAuthorizing || isResolvingCertificate ? attachedPendingID : nil
    }

    /// The gate of `authorizeAndSign` for a conversion whose record is signed: the checks that
    /// still apply to the client signature, then `resumeRecordFirst`.
    func authorizePendingRecordFirst(viaMobile: Bool) async {
        if !settingsStore.ezzkAccountController.isDemoMode, signingProviderIsDemo {
            lastError = EZZKError.demoSignatureOutsideDemo.errorDescription
            return
        }
        if let loadError = evidenceStore.loadError {
            lastError = loadError
            return
        }
        if !viaMobile, !signingProviderIsDemo, !mandateRequirementSatisfied {
            lastError = Self.noMandateMessage
            return
        }
        await resumeRecordFirst(viaMobile: viaMobile)
    }

    /// Picks up a record-first conversion where it stopped: waiting for EZZK, or the client
    /// signature. Refuses when the EZZK mode or the form changed since the record was signed,
    /// and for E→E when the original's documents or their order changed.
    func resumeRecordFirst(viaMobile: Bool) async {
        guard let pending = recordFirstPending else { return }
        if viaMobile {
            lastError = Self.recordFirstMobileMessage
            return
        }
        guard pending.mode == settingsStore.ezzkAccountController.mode else {
            lastError = Self.recordFirstModeChangedMessage
            return
        }
        // A conversion opened from the store signs its stored files: its original and form are
        // not on screen and cannot have been changed here.
        if !isLoadedPendingConversion {
            if let refusal = recordFirstSessionRefusal(pending) {
                lastError = refusal
                return
            }
        }
        do {
            try await continueRecordFirst()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Why a conversion this session ran itself cannot go on: its original or form changed.
    private func recordFirstSessionRefusal(_ pending: RecordFirstPending) -> String? {
        if pending.direction == .electronicToElectronic,
           electronicOriginal?.documents.map(\.sha256) != pending.originalFingerprints {
            return Self.recordFirstOriginalChangedMessage
        }
        guard Self.formMatches(attestation, signed: pending.attestation) else {
            return Self.recordFirstFormChangedMessage
        }
        return nil
    }

    /// The fields the advocate can still edit on the authorize screen, compared with the form
    /// signed into the record. The evidence number and times come from the pending value.
    static func formMatches(_ current: AttestationData, signed: AttestationData) -> Bool {
        var current = current
        current.evidenceNumber = signed.evidenceNumber
        current.evidenceNumberAllocatedAt = signed.evidenceNumberAllocatedAt
        current.evidenceNumberMode = signed.evidenceNumberMode
        current.conversionExecutionDateTime = signed.conversionExecutionDateTime
        return current == signed
    }

    private func continueRecordFirst() async throws {
        guard var pending = recordFirstPending else { return }
        if pending.stage == .awaitingEZZK, !settingsStore.recordFirstPendingStore.hasDelivery(id: pending.recordID) {
            switch await checkEZZKOnce(pending) {
            case .processed:
                pending.stage = .signingClientContainer
                attachRecordFirstPending(pending)
            case .waiting:
                // The watcher asks EZZK from here on and notifies; the clause is signed only
                // when the advocate finishes the conversion (owner's decision of 2026-11-19).
                lastError = nil
                result = nil
                outputDirectory = nil
                step = .done
                recordFirstNotifier?.requestAuthorizationIfNeeded()
                return
            case .stopped:
                return
            }
        }
        do {
            try await signClientContainer(pending)
        } catch let error as SigningError where Self.recordFirstClientMessagesSayHowToGoOn.contains(error) {
            throw error
        } catch {
            throw RecordFirstClientSignatureError(error)
        }
    }

    /// Client signature failures whose own message already says what happens next.
    private static var recordFirstClientMessagesSayHowToGoOn: [SigningError] {
        [.signingFailed(recordFirstMissingRowMessage), .signingFailed(recordFirstSinglePDFIncompleteMessage),
         .signingFailed(recordFirstSinglePDFPrefixChangedMessage)]
    }

    private enum FirstEZZKCheck { case processed, waiting, stopped }

    /// Sends the row when it is not sent yet, then asks EZZK once (Demo answers at once). A
    /// refused send keeps the conversion and says why; a rejected record or a lost row ends it.
    private func checkEZZKOnce(_ pending: RecordFirstPending) async -> FirstEZZKCheck {
        guard let row = evidenceStore.record(id: pending.recordID) else { return endRecordFirst(nil) }
        if [.signed, .queuedForSubmission, .submissionFailed, .late].contains(row.status) {
            // Not sent yet, or EZZK did not know the number after a lost reply: send it (the
            // coordinator never resends an unknown outcome blindly).
            analysisProgressText = "Odosielam záznam do EZZK…"
            let refusal = await submitRecordFirst(pending.recordID)
            if let refusal, evidenceStore.record(id: pending.recordID)?.status.isSubmissionPendingState == true {
                lastError = refusal
                return .stopped
            }
        }
        if let sent = evidenceStore.record(id: pending.recordID),
           sent.status == .acceptedForProcessing || sent.status == .outcomeUnknown {
            analysisProgressText = "Overujem v EZZK…"
            // A busy row (the periodic check has it) is the watcher's to look at next.
            _ = await (recordFirstLookup ?? { [settingsStore] id in await settingsStore.statusChecker.verify(id: id) })(pending.recordID)
        }
        guard let checked = evidenceStore.record(id: pending.recordID) else { return endRecordFirst(nil) }
        submissionStatus = checked.status
        // The watcher cannot advance a read-only register. Retain the pending conversion
        // and show the write failure instead of promising background verification.
        if let loadError = evidenceStore.loadError {
            lastError = loadError
            return .stopped
        }
        switch checked.status {
        case .processed: return .processed
        case .rejected, .recordUnsigned: return endRecordFirst(checked)
        default: return .waiting
        }
    }

    /// The record cannot lead to a clause: rejected, unsigned, or its row is gone.
    private func endRecordFirst(_ row: EvidenceRecord?) -> FirstEZZKCheck {
        startNewRecordAttempt()
        switch row?.status {
        case .rejected?:
            lastError = Self.recordFirstRejectedMessage(code: row?.ezzkResultCode, description: row?.ezzkResultDescription)
        case .recordUnsigned?:
            lastError = row?.ezzkResultDescription ?? Self.recordFirstMissingRowMessage
        default:
            lastError = Self.recordFirstMissingRowMessage
        }
        return .stopped
    }

    /// Sends the row; returns the refusal reason when the checker would not act on it.
    private func submitRecordFirst(_ id: UUID) async -> String? {
        let result = await settingsStore.statusChecker.submit(id: id)
        if case .refused(let reason) = result, reason != EZZKStatusChecker.rowBusyMessage { return reason }
        return nil
    }

    /// Under the order of 1. 1. 2027 the client PDF is signed only after EZZK processed the
    /// record, which spends the number, so the engine's PDF/A-3b check of the appended clause
    /// runs before the record is signed: a failure leaves no row and an unused number.
    func checkAppendedClauseBeforeRecord(source: Data, clause appendedClause: AppendedClause) async throws {
        analysisProgressText = "Kontrolujem PDF/A s doložkou…"
        let runner = pdfClauseCheckRunner
        do {
            try await Task.detached(priority: .userInitiated) {
                try runner.check(source: source, clause: appendedClause)
            }.value
        } catch PdfClauseCheckRunner.Failure.notCompliant(let lines) {
            // The advocate sees the Slovak summary; veraPDF's rules go to the system log.
            Self.logPDFACheckFailure(lines)
            throw PdfClauseCheckRunner.Failure.notCompliant(lines)
        }
    }

    private static let clientLockFailure =
        "Výstup pre klienta sa nepodpísal. Skontrolujte prístup k priečinku evidencie a či už výstup nevznikol."

    static let recordFirstDeliveryUncertainMessage =
        "Uložený výstup alebo jeho záznam sa nepodarilo overiť. Podpis sa nezopakoval. Skontrolujte pôvodný súbor a register konverzií."

    private func signClientContainer(_ pending: RecordFirstPending) async throws {
        guard settingsStore.statusChecker.hold(pending.recordID) else {
            lastError = EZZKStatusChecker.rowBusyMessage
            return
        }
        defer { settingsStore.statusChecker.release(pending.recordID) }

        // Separate app instances have separate in-memory holds. Lock this record only,
        // before checking its current delivery state and through the final write.
        let path = settingsStore.storageRoot
            .appendingPathComponent("Evidence/.client-signature-\(pending.recordID.uuidString).lock").path
        let descriptor = open(path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            lastError = errno == EWOULDBLOCK ? EZZKStatusChecker.rowBusyMessage : Self.clientLockFailure
            return
        }
        defer { close(descriptor) }
        // A contender may have opened an old file just before its owner unlinked it.
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_nlink == 1, info.st_size == 0,
              info.st_mode & S_IFMT == S_IFREG else {
            lastError = Self.clientLockFailure
            return
        }
        defer {
            var current = stat()
            if lstat(path, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino {
                unlink(path)
            }
        }
        guard !Task.isCancelled else {
            lastError = "Podpisovanie bolo zrušené."
            return
        }
        let pendingStore = settingsStore.recordFirstPendingStore
        if pendingStore.hasDelivery(id: pending.recordID) {
            // Crash or failed register write. Never call the signer again, even if the
            // file disappeared, its bytes changed or another writer modified this row.
            guard let current = evidenceStore.recordIfCurrent(id: pending.recordID),
                  let receipt = try? pendingStore.delivery(id: pending.recordID),
                  let row = try? receipt.deliveredRow(current, pending: pending),
                  (try? receipt.verifiesFile(in: pending.directory)) == true,
                  current.deliveredFileName?.isEmpty == false || evidenceStore.upsert(row) else {
                lastError = evidenceStore.loadError ?? Self.recordFirstDeliveryUncertainMessage
                return
            }
            outputDirectory = pending.directory
            submissionStatus = row.status
            lastError = discardRecordFirstPending() ? nil : Self.recordFirstCleanupFailedMessage
            step = .done
            return
        }
        guard let record = evidenceStore.recordIfCurrent(id: pending.recordID) else {
            if let error = evidenceStore.loadError {
                lastError = error
                return
            }
            startNewRecordAttempt()
            throw SigningError.signingFailed(Self.recordFirstMissingRowMessage)
        }
        if record.deliveredFileName?.isEmpty == false {
            outputDirectory = pending.directory
            submissionStatus = record.status
            lastError = discardRecordFirstPending() ? nil : Self.recordFirstCleanupFailedMessage
            step = .done
            return
        }
        guard let identityID = selectedIdentityID else { throw SigningError.identityUnavailable }
        guard record.status == .processed, record.ezzkMode == pending.mode,
              record.evidenceNumber == pending.evidenceNumber, record.direction == pending.direction,
              record.fingerprintSHA256Hex == pending.fingerprint,
              record.clientOutput == nil || record.clientOutput == pending.clientOutput else {
            lastError = Self.recordFirstRowMismatchMessage
            return
        }
        if recordFirstPersistWarning != nil {
            attachRecordFirstPending(pending)
            guard recordFirstPersistWarning == nil else {
                lastError = Self.clientLockFailure
                return
            }
        }
        analysisProgressText = "Autorizujem kvalifikovaným podpisom…"
        let signed: SignedConversionResult
        if pending.direction == .electronicToElectronic {
            // E→E signs exactly what its order of today signs (`signE2EClientOutput`): the new
            // document with the clause XDCF in an ASiC-E (a kept PDF/A through the engine's
            // signed-source wrapping), or the one PDF with the clause appended.
            let appendedClause: AppendedClause?
            if pending.clientOutput == .singlePDF {
                // Never the container instead: the record already names the one PDF.
                guard let clause = pending.appendedClause, pending.fixedTarget != nil else {
                    throw SigningError.signingFailed(Self.recordFirstSinglePDFIncompleteMessage)
                }
                // A resume may run with another signer than the one the conversion started with.
                guard signingProvider.supportsAppendedClause else {
                    throw SigningError.signingFailed(ZakoSinglePDFDelivery.engineRefusal)
                }
                appendedClause = clause
            } else {
                appendedClause = nil
            }
            let output = try await signE2EClientOutput(
                newDocument: pending.finalPDF,
                containerDocumentName: pending.containerDocumentName,
                containerFiles: pending.containerFiles,
                appendedClause: appendedClause,
                identityID: identityID,
                stamps: pending.stampsSignatures,
                tsaURL: pending.clientTimestampURL,
                timestampServers: pending.clientTimestampURL.map { [$0] },
                prefixChangedMessage: Self.recordFirstSinglePDFPrefixChangedMessage)
            signed = output.signed
        } else if pending.clientOutput == .singlePDF {
            // Never the container instead: the record already names the one PDF.
            guard let appendedClause = pending.appendedClause, pending.fixedTarget != nil else {
                throw SigningError.signingFailed(Self.recordFirstSinglePDFIncompleteMessage)
            }
            // A resume may run with another signer than the one the conversion started with.
            guard signingProvider.supportsAppendedClause else {
                throw SigningError.signingFailed(ZakoSinglePDFDelivery.engineRefusal)
            }
            // The engine appends the stored clause to the PDF/A and signs the whole as PAdES.
            signed = try await middlewareInput.during(asksEIDForBOK) {
                try await signingProvider.sign(SigningRequest(
                    pdfData: pending.finalPDF,
                    identityID: identityID,
                    includeTimestamp: pending.stampsSignatures,
                    tsaURL: pending.clientTimestampURL,
                    outputFormat: .embeddedPAdES,
                    pin: signingPIN.isEmpty ? nil : signingPIN,
                    filename: pending.containerDocumentName,
                    timestampServers: pending.clientTimestampURL.map { [$0] },
                    appendedClause: appendedClause))
            }
            guard Self.singlePDFKeepsSource(signed, source: pending.finalPDF) else {
                throw SigningError.signingFailed(Self.recordFirstSinglePDFPrefixChangedMessage)
            }
        } else {
            signed = try await middlewareInput.during(asksEIDForBOK) {
                try await signingProvider.sign(SigningRequest(
                    pdfData: pending.finalPDF,
                    identityID: identityID,
                    includeTimestamp: pending.stampsSignatures,
                    tsaURL: pending.clientTimestampURL,
                    pin: signingPIN.isEmpty ? nil : signingPIN,
                    extraFiles: pending.containerFiles,
                    filename: pending.containerDocumentName,
                    signsExtraFilesAsDataObjects: true,
                    timestampServers: pending.clientTimestampURL.map { [$0] }))
            }
            guard let asic = signed.asicData else {
                throw SigningError.signingFailed("Podpis doložky a dokumentu nevrátil kontajner ASiC-E.")
            }
            let containerCheck = ASiCEContainerVerifier().verify(asic)
            guard containerCheck.isValid else {
                throw ComplianceValidationError(domain: "ASiC-E kontajner", issues: containerCheck.issues)
            }
        }

        analysisProgressText = "Ukladám a zapisujem do evidencie…"
        try FileManager.default.createDirectory(at: pending.directory, withIntermediateDirectories: true)
        let preferred: URL
        let bytes: Data
        if pending.clientOutput == .singlePDF, let target = pending.fixedTarget {
            preferred = target
            bytes = signed.pdfData
        } else {
            guard let asic = signed.asicData else {
                throw SigningError.signingFailed("Podpis nevrátil kontajner ASiC-E.")
            }
            preferred = ConversionOutputNaming.uniqueURL(
                in: pending.directory,
                fileName: ConversionOutputNaming.asicFileName(pdfFileName: pending.containerDocumentName))
            bytes = asic
        }
        let fallback = ConversionOutputNaming.deliveredToFallback(
            outputDirectory: pending.directory, fallback: settingsStore.outputDirectory, sourceURL: sourceURL)
        let deliveredTarget: URL
        do {
            // Both PDFs and containers use a no-replace move. If the name was taken,
            // persist the new destination before attempting the next move.
            deliveredTarget = try Self.writeWithoutOverwriting(bytes, preferred: preferred) { target in
                let receipt = try RecordFirstDelivery(row: record, pending: pending, target: target,
                                                      bytes: bytes, fallback: fallback)
                try pendingStore.saveDelivery(receipt, id: record.id)
            }
        } catch {
            if pendingStore.hasDelivery(id: record.id) {
                lastError = Self.recordFirstDeliveryUncertainMessage
                return
            }
            throw error
        }
        outputDirectory = pending.directory
        let current = evidenceStore.record(id: record.id)
        let receipt = try? pendingStore.delivery(id: record.id)
        let row = current.flatMap { try? receipt?.deliveredRow($0, pending: pending) }
        guard saveDeliveredRecord(row ?? record, signed: signed, deliveredTarget: deliveredTarget,
                                  canRegister: row != nil) else {
            // Keep the durable pending conversion and receipt for explicit reconciliation.
            // The done screen still links to the successfully delivered client file.
            detachRecordFirstPending()
            lastError = [lastError, "Po opätovnom spustení zvoľte Dokončiť konverziu. Chevron7 overí uložený výstup bez nového podpisu."]
                .compactMap { $0 }.joined(separator: " ")
            return
        }
        submissionStatus = record.status
        lastError = discardRecordFirstPending() ? nil : Self.recordFirstCleanupFailedMessage
        result = signed
        step = .done
    }
}
