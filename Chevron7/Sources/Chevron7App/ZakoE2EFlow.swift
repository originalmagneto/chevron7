// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import OSLog
import AppKit
import PDFKit
import Chevron7Kit

/// Whether E→E may run in Ostrá evidencia at all. Off until a conversion has been verified end
/// to end in Testovacia evidencia (owner's condition, 2026-10-16); then it still needs a
/// qualified validation service's report per conversion.
enum E2EProductionPolicy {
    static let enabled = false
    static let refusalMessage = "Zaručenú konverziu elektronického dokumentu Chevron7 v ostrej evidencii zatiaľ nevykonáva: najprv sa overuje v testovacej evidencii. Použite skúšobný režim alebo testovaciu evidenciu."
}

/// Guaranteed conversion of an electronic document to a new electronic document (E→E,
/// § 35 ods. 1 písm. c) and § 36 ods. 4 zákona č. 305/2013 Z. z.). The client's signatures are
/// verified first, the PDF stays byte for byte when it is PDF/A without attachments and the
/// output is the ASiC-E container (else a new PDF/A-2b; the one-PDF output always converts,
/// because pages appended after the client's signatures would leave them changed after
/// signing), and the clause and record follow the official E→E forms. Signing, the register
/// and EZZK are the P→E path. Spec: `docs/superpowers/specs/2026-10-16-zako-e2e-design.md`.
extension ZakoSessionStore {
    static let e2eMobileMessage = "Zaručenú konverziu elektronického dokumentu autorizujte kartou s mandátnym certifikátom."
    static let e2eNeedsQualifiedValidationMessage = "V ostrej evidencii treba podpisy klienta overiť kvalifikovanou službou validácie (§ 3 ods. 4 vyhlášky č. 70/2021 Z. z.). Pripojte jej výsledok pri overení; službu pridáte v Nastaveniach, EZZK, Rozšírené nastavenia, Kvalifikovaná služba validácie."

    func resetElectronicOriginal() {
        electronicOriginal = nil
        e2eDecision = nil
        isVerifying = false
        verificationError = nil
        undeterminedConfirmed = false
        qualifiedReport = nil
        qualifiedReportConfirmed = false
        qualifiedReportError = nil
        rasterConversionOffered = false
        rasterConversionApproved = false
    }

    /// Ostrá evidencia needs a qualified validation service's sealed output (owner's decision of
    /// 2026-10-16); Demo and Testovacia evidencia keep Chevron7's own validation report.
    var e2eNeedsQualifiedReport: Bool {
        settingsStore.ezzkAccountController.mode == .production
    }

    /// The order by the Mac's clock for the current EZZK mode and the preview setting. EZZK's
    /// own time still decides at authorization.
    var expectedRegimeNow: ZakoRegime {
        ZakoRegime.resolve(conversionTime: Date(), mode: settingsStore.ezzkAccountController.mode,
                           preview: settings.zakoRecordFirstPreview).regime
    }

    /// Why the 1. 1. 2027 order cannot convert this original: record 1.2 names every
    /// authorization by its type, and a qualification DSS left undecided has none. Said at
    /// verification, so the advocate never reaches the card and PIN for a conversion that
    /// cannot succeed. Nil before verification or in today's order.
    var e2eRecordFirstRefusal: String? {
        guard direction == .electronicToElectronic, recordFirstPending == nil,
              let original = electronicOriginal, expectedRegimeNow == .recordFirst,
              let unmappable = ConversionRecordE2E12Renderer.unmappableAuthorizations(original).first else {
            return nil
        }
        return Self.e2eUndeterminedQualificationMessage(unmappable)
    }

    /// Whether the verification view lets the advocate go on to the clause: the gate, and the
    /// 1. 1. 2027 order's refusal by the Mac's clock.
    var canLeaveVerification: Bool {
        canContinueFromVerification && e2eRecordFirstRefusal == nil
    }

    /// Whether the verification step may hand over to the clause step.
    var canContinueFromVerification: Bool {
        guard electronicOriginal != nil, let decision = e2eDecision else { return false }
        switch decision {
        case .blocked: return false
        case .needsConfirmation: guard undeterminedConfirmed else { return false }
        case .ready: break
        }
        if e2eNeedsQualifiedReport {
            guard let qualifiedReport else { return false }
            return qualifiedReport.binding == .matched || qualifiedReportConfirmed
        }
        return true
    }

    /// The default "Druh dokumentu" of a file in a container with several files.
    static let defaultE2EDocumentKind = "Iný dokument"

    /// The "Druh dokumentu" of each file of a container with several files, in order; empty
    /// for any other original. The record carries these, the E→E clause carries none.
    var e2eFileDocumentTypes: [(file: ElectronicOriginal.File, type: String)] {
        guard let original = electronicOriginal, original.kind == .asicEMultiple else { return [] }
        return original.files.map { file in
            (file, attestation.originalDocumentTypeLabels[file.entryName]?
                .trimmingCharacters(in: .whitespaces) ?? "")
        }
    }

    /// Whether every original document has its "Druh dokumentu": each file of a container with
    /// several files, else the one common value.
    var e2eDocumentTypesFilled: Bool {
        let files = e2eFileDocumentTypes
        if !files.isEmpty { return files.allSatisfy { !$0.type.isEmpty } }
        return !attestation.originalDocumentTypeLabel.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Gives every file of a container with several files its own explicit "Druh dokumentu", so
    /// no file silently falls back to a value set elsewhere.
    func fillDefaultFileDocumentTypes() {
        guard let original = electronicOriginal, original.kind == .asicEMultiple else { return }
        for file in original.files
        where (attestation.originalDocumentTypeLabels[file.entryName] ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            attestation.originalDocumentTypeLabels[file.entryName] = Self.defaultE2EDocumentKind
        }
    }

    var e2eReadyToAuthorize: Bool {
        canContinueFromVerification
            && e2eDocumentTypesFilled
            && !attestation.originalDocumentTypeLabel.trimmingCharacters(in: .whitespaces).isEmpty
            && !attestation.newDocumentName.trimmingCharacters(in: .whitespaces).isEmpty
            && !attestation.performingPerson.fullName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Opens a signed PDF or an ASiC-E as the original of an E→E conversion and verifies it.
    func loadElectronicOriginal(at url: URL, outputDirectory: URL? = nil, sourceName: String? = nil) async {
        lastError = nil
        resetSession(keepingProfile: true)
        sourceAccessIsActive = url.startAccessingSecurityScopedResource()
        outputDirectoryOverride = outputDirectory
        sourceNameOverride = sourceName
        guard let data = try? Data(contentsOf: url) else {
            lastError = "Súbor sa nepodarilo otvoriť."
            return
        }
        let pdfData = data.starts(with: Data("%PDF".utf8)) ? data : ASiCEContainerVerifier.extractPDFData(data)
        document = pdfData.flatMap(PDFDocument.init(data:))
        documentData = pdfData
        sourceURL = url
        let stem = sourceName ?? url.deletingPathExtension().lastPathComponent
        attestation.originalDocumentName = url.lastPathComponent
        // The new document is always a PDF, so its default name says so, as the delivered file
        // does (`ConversionOutputNaming.containerDocumentName`).
        attestation.newDocumentName = stem + ".pdf"
        // The clause and the record name the advocate from the active profile, as P→E does.
        attestation.performingPerson = activeProfile()
        attestation.usedDeviceDescription = E2EFormModel.defaultUsedDevice
        step = .verification
        await verifyElectronicOriginal()
        // A container without a PDF (images only) still gets a preview; the conversion itself
        // never reads it (the new document is `PdfaFromSigned --merge`).
        if document == nil, let original = electronicOriginal, !original.files.isEmpty {
            document = Self.previewDocument(of: original.files)
        }
    }

    /// Validates the original against the trusted lists and reads what the clause and record
    /// need. A new verification replaces the previous one and every confirmation made on it.
    func verifyElectronicOriginal() async {
        guard let sourceURL, !isVerifying else { return }
        isVerifying = true
        defer { isVerifying = false }
        verificationError = nil
        undeterminedConfirmed = false
        qualifiedReport = nil
        qualifiedReportConfirmed = false
        qualifiedReportError = nil
        rasterConversionOffered = false
        rasterConversionApproved = false
        // The advocate's file order is session state: a new verification of the same files keeps it.
        let chosenOrder = electronicOriginal.map { $0.files.map(\.entryName) } ?? []
        electronicOriginal = nil
        e2eDecision = nil
        do {
            let evidence = try await IntegrationValidationBroker.shared.run { [signingProvider] in
                try await signingProvider.conversionEvidence(for: sourceURL)
            }
            let data = try Data(contentsOf: sourceURL)
            var original = try ElectronicOriginal.make(sourceName: sourceURL.lastPathComponent, sourceData: data,
                                                       evidence: evidence)
            if original.kind == .asicEMultiple, chosenOrder.count == original.files.count,
               Set(chosenOrder) == Set(original.files.map(\.entryName)) {
                original = original.reordered(entryNames: chosenOrder)
            }
            electronicOriginal = original
            fillDefaultFileDocumentTypes()
            e2eDecision = E2EVerificationGate.decide(original)
        } catch {
            verificationError = error.localizedDescription
        }
    }

    /// A preview of a container's files in order: PDFs as they are, a PNG or JPEG as one page.
    /// Nil when no file can be shown.
    static func previewDocument(of files: [ElectronicOriginal.File]) -> PDFDocument? {
        let preview = PDFDocument()
        for file in files {
            switch file.kind {
            case .pdf:
                // Copies: a page moved out of its own document dangles once that document is freed.
                guard let pdf = PDFDocument(data: file.data) else { continue }
                for index in 0..<pdf.pageCount {
                    if let page = pdf.page(at: index)?.copy() as? PDFPage {
                        preview.insert(page, at: preview.pageCount)
                    }
                }
            case .png, .jpeg:
                // Only bytes that decode to a bitmap: PDFKit does not survive a broken image.
                guard let bitmap = NSBitmapImageRep(data: file.data), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else {
                    continue
                }
                let image = NSImage(size: bitmap.size)
                image.addRepresentation(bitmap)
                if let page = PDFPage(image: image) {
                    preview.insert(page, at: preview.pageCount)
                }
            case .other:
                continue
            }
        }
        return preview.pageCount > 0 ? preview : nil
    }

    func confirmUndetermined() {
        undeterminedConfirmed = true
    }

    /// Imports a qualified validation service's sealed report for this original.
    func attachQualifiedReport(at url: URL) async {
        guard let original = electronicOriginal else { return }
        qualifiedReportError = nil
        qualifiedReport = nil
        qualifiedReportConfirmed = false
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let sealEvidence = try await IntegrationValidationBroker.shared.run { [signingProvider] in
                try await signingProvider.conversionEvidence(for: url)
            }
            qualifiedReport = try QualifiedValidationReport.accept(reportData: data, fileName: url.lastPathComponent,
                                                                   reportEvidence: sealEvidence, original: original)
        } catch {
            qualifiedReportError = error.localizedDescription
        }
    }

    /// The report shown and stored as the verification evidence: the qualified one when
    /// attached, else Chevron7's ETSI report.
    var validationReportForSaving: (data: Data, fileName: String)? {
        if let qualifiedReport {
            return (qualifiedReport.data, qualifiedReport.fileName)
        }
        guard let original = electronicOriginal else { return nil }
        let stem = (original.sourceName as NSString).deletingPathExtension
        return (original.evidence.etsiReport, "\(stem).overenie.xml")
    }

    /// The body of `authorizeAndSign` for E→E, after its common checks (mode, Demo provider,
    /// register, mandate certificate, the phone in the new order). `expectedRegime` is the order
    /// by the Mac's clock, used for every check before an evidence number; EZZK's time decides.
    func authorizeElectronicOriginal(viaMobile: Bool, ezzkMode: AppSettings.EZZKMode,
                                     expectedRegime: ZakoRegime.Resolution? = nil) async {
        if viaMobile {
            lastError = Self.e2eMobileMessage
            return
        }
        if ezzkMode == .production, !E2EProductionPolicy.enabled {
            lastError = E2EProductionPolicy.refusalMessage
            return
        }
        let expected = expectedRegime ?? ZakoRegime.resolve(conversionTime: Date(), mode: ezzkMode,
                                                            preview: settings.zakoRecordFirstPreview)
        // The client output is read once: the whole conversion delivers what was chosen here.
        let deliversSinglePDF = settings.zakoClientOutput == .singlePDF
        // One PDF needs the engine and a card and is not yet run in Ostrá evidencia: refused
        // before anything is converted or a number is allocated.
        if deliversSinglePDF,
           let refusal = ZakoSinglePDFDelivery.refusal(mode: ezzkMode, viaMobile: viaMobile,
                                                       provider: signingProvider) {
            lastError = refusal
            return
        }
        guard let original = electronicOriginal, canContinueFromVerification else {
            lastError = e2eNeedsQualifiedReport && qualifiedReport == nil
                ? Self.e2eNeedsQualifiedValidationMessage
                : "Dokončite overenie podpisov pôvodného dokumentu."
            return
        }
        guard e2eReadyToAuthorize else {
            lastError = "Vyplňte druh dokumentu a názov nového dokumentu."
            return
        }
        // The production gate comes before an evidence number, so none is spent on a refusal.
        if e2eNeedsQualifiedReport, qualifiedReport == nil {
            lastError = Self.e2eNeedsQualifiedValidationMessage
            return
        }
        // Record 1.2 names every authorization by its type; a qualification DSS left undecided
        // has none, so the new order refuses it before anything is converted or allocated. The
        // verification step says so already by the Mac's clock; this check stays as the guard.
        if expected.regime == .recordFirst,
           let unmappable = ConversionRecordE2E12Renderer.unmappableAuthorizations(original).first {
            lastError = Self.e2eUndeterminedQualificationMessage(unmappable)
            return
        }
        // § 36 ods. 4 písm. c): the new document, made before an evidence number is allocated so
        // a failed conversion never costs one. A PDF/A without attachments stays byte for byte
        // with the client's signatures; anything else becomes a new PDF/A-2b. One PDF always
        // converts: the clause pages and attachment appended after the client's signatures would
        // leave them reported as changed after signing (spec 2026-11-17, 5.4).
        let keepsOriginal: Bool
        switch original.plan {
        case .keep: keepsOriginal = !deliversSinglePDF
        case .convert: keepsOriginal = false
        }
        let newDocument: Data
        if keepsOriginal {
            newDocument = original.pdfData
        } else {
            analysisProgressText = "Konvertujem do PDF/A…"
            do {
                if original.kind == .asicEMultiple {
                    // Every file of the container, in the advocate's order, joined into one PDF/A.
                    newDocument = try pdfaFromSignedRunner.merge(original.files.map { ($0.data, $0.displayName) },
                                                                 title: attestation.newDocumentName,
                                                                 raster: rasterConversionApproved)
                } else {
                    newDocument = try pdfaFromSignedRunner.convert(original.pdfData, title: attestation.newDocumentName,
                                                                     raster: rasterConversionApproved)
                }
            } catch PdfaFromSignedRunner.Failure.notCompliant {
                rasterConversionOffered = true
                lastError = Self.rasterOfferMessage
                return
            } catch {
                lastError = error.localizedDescription
                return
            }
        }
        let directory = ConversionOutputNaming.outputDirectory(
            sourceURL: sourceURL,
            preferredDirectory: outputDirectoryOverride,
            fallback: settingsStore.outputDirectory)
        var containerDocumentName = ConversionOutputNaming.containerDocumentName(
            newDocumentName: attestation.newDocumentName,
            fallback: attestation.originalDocumentName)
        // One PDF: the delivered file's name is fixed before any clause names it, so clause,
        // record and file agree; a name already taken in the folder (the client's own PDF
        // usually) is never reused.
        let singlePDFTarget: URL?
        if deliversSinglePDF {
            let target = ZakoSinglePDFDelivery.fixedTarget(in: directory, containerDocumentName: containerDocumentName)
            containerDocumentName = target.lastPathComponent
            singlePDFTarget = target
        } else {
            singlePDFTarget = nil
        }
        // Both forms are rendered and checked against the official schemas with a placeholder
        // number before EZZK is asked for a real one, so a form error never costs a number. The
        // record is the form of the order the Mac's clock expects.
        if let issue = dryRunE2EForms(original: original, newDocument: newDocument,
                                      containerDocumentName: containerDocumentName,
                                      deliveredAsSinglePDF: deliversSinglePDF,
                                      recordForm: FormPackRepository.recordForm(
                                          of: FormPackRepository.e2ePack(at: expected.formPackDate))) {
            lastError = issue.advice
            if let detail = issue.technicalDetail {
                Self.e2eLogger.error("E→E form dry run failed: \(detail, privacy: .public)")
            }
            return
        }
        if needsFreshEvidenceNumber {
            analysisProgressText = "Získavam evidenčné číslo z EZZK…"
            attestation.evidenceNumber = nil
            attestation.evidenceNumberAllocatedAt = nil
            attestation.evidenceNumberMode = nil
            evidenceNumberError = nil
            await fetchEvidenceNumber()
            guard !needsFreshEvidenceNumber else {
                if lastError == nil { lastError = evidenceNumberError ?? AttestationValidationError.missingEvidenceNumber.errorDescription }
                return
            }
        }

        do {
            analysisProgressText = "Zisťujem dôveryhodný čas…"
            let conversionTime = try await ezzkService.serverTime()
            guard EZZKEvidenceNumberPolicy.isUsable(allocatedAt: attestation.evidenceNumberAllocatedAt,
                                                    at: conversionTime) else {
                evidenceNumberError = EZZKError.evidenceNumberExpired.errorDescription
                throw EZZKError.evidenceNumberExpired
            }
            // The conversion time decides the order and the record's form.
            let regime = ZakoRegime.resolve(conversionTime: conversionTime, mode: ezzkMode,
                                            preview: settings.zakoRecordFirstPreview)
            if let refusal = regime.refusal {
                lastError = refusal
                return
            }
            let formPack = FormPackRepository.e2ePack(at: regime.formPackDate)
            serverTimeUsed = conversionTime
            attestation.conversionExecutionDateTime = conversionTime

            analysisProgressText = "Vytváram osvedčovaciu doložku…"
            // The register row is built from the values the forms were rendered from, captured
            // here before any further await, so it can never differ from the signed record.
            let signedAttestation = attestation
            let signedReport = qualifiedReport
            let documentPageCount = document?.pageCount
            let model = try E2EFormModel.make(original: original, attestation: signedAttestation,
                                              newDocumentName: containerDocumentName, newDocumentData: newDocument,
                                              usedDevice: signedAttestation.usedDeviceDescription,
                                              qualifiedReport: signedReport?.data,
                                              deliveredAsSinglePDF: deliversSinglePDF)
            let builder = E2EDeliveryBuilder()
            let clause: E2EDeliveryBuilder.Clause
            let recordDelivery: ZakoRecordDelivery
            do {
                // The real forms in the order EZZK's time decided, checked before anything is
                // signed: when it differs from the Mac's clock, this is the check of the forms
                // of that order (an undecided qualification is refused here in the new one).
                clause = try builder.clause(model)
                recordDelivery = try builder.record(model, form: FormPackRepository.recordForm(of: formPack))
            } catch {
                // Passed with the placeholder; the number stays in the pool for the next try.
                let issue = E2EFormIssue.from(error)
                lastError = issue.advice
                return
            }

            // One PDF: the clause's readable pages, rendered from the very clause XML that is
            // attached, before anything is signed.
            let clauseFileName = ConversionOutputNaming.containerClauseName(evidenceNumber: signedAttestation.evidenceNumber)
            let appendedClause: AppendedClause?
            if deliversSinglePDF {
                analysisProgressText = "Pripravujem strany osvedčovacej doložky…"
                appendedClause = try await ZakoSinglePDFDelivery.appendedClause(
                    clauseXML: Data(clause.xml.utf8),
                    clauseXDCF: clause.xdcf,
                    clauseFileName: clauseFileName,
                    form: .clauseE2E_1_3,
                    renderer: clausePageRenderer)
            } else {
                appendedClause = nil
            }
            // In the new order the one PDF is checked as PDF/A-3b before the record is signed.
            if regime.regime == .recordFirst, let appendedClause {
                try await checkAppendedClauseBeforeRecord(source: newDocument, clause: appendedClause)
            }

            analysisProgressText = "Autorizujem kvalifikovaným podpisom…"
            if isCertificateTypePending {
                analysisProgressText = "Overujem certifikát na karte…"
                let resolved = await middlewareInput.during(asksEIDForBOK) {
                    await signingProvider.resolveIdentities(pin: signingPIN)
                }
                guard let resolved, !resolved.isEmpty else { throw SigningError.identityUnavailable }
                identities = resolved
                selectedIdentityID = resolved.first(where: { $0.isMandateCertificate })?.id ?? resolved.first?.id
            }
            if requiresMandateOverride {
                lastError = "Zvolený certifikát nie je mandátnym certifikátom pre zaručenú konverziu. Pokračovanie je možné len s výslovným override (audit záznam)."
                return
            }
            guard let identityID = selectedIdentityID else { throw SigningError.identityUnavailable }
            // The record and the container are XAdES; the one PDF is PAdES and keeps the PAdES
            // order (BOSA first).
            let timestamps = try zakoTimestampChoice()
            let clientTimestamps = deliversSinglePDF ? try zakoTimestampChoice(signsPAdES: true) : timestamps
            let containerFiles = deliversSinglePDF ? [] : ASiCEPackager().zakoContainer(
                pdfData: newDocument,
                pdfFileName: containerDocumentName,
                dolozkaXML: clause.xdcf,
                dolozkaFileName: clauseFileName)
            let clientOutput: AppSettings.ZakoClientOutput = deliversSinglePDF ? .singlePDF : .asicContainer

            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if regime.regime == .recordFirst {
                guard let number = signedAttestation.evidenceNumber else { throw SigningError.identityUnavailable }
                let pending = RecordFirstPending(
                    recordID: currentRecordID,
                    stage: .awaitingEZZK,
                    direction: .electronicToElectronic,
                    originalFingerprints: original.documents.map(\.sha256),
                    // The row is looked up in the EZZK that allocated the number.
                    mode: signedAttestation.evidenceNumberMode ?? ezzkMode,
                    evidenceNumber: number,
                    conversionTime: conversionTime,
                    finalPDF: newDocument,
                    fingerprint: Self.hex(model.newDocument.sha256),
                    containerDocumentName: containerDocumentName,
                    containerFiles: containerFiles,
                    directory: directory,
                    stampsSignatures: timestamps.stamps,
                    timestampServers: timestamps.servers,
                    tsaURL: timestamps.tsaURL,
                    attestation: signedAttestation,
                    clientOutput: clientOutput,
                    appendedClause: appendedClause,
                    fixedTarget: singlePDFTarget,
                    clientTimestampServers: clientTimestamps.servers,
                    clientTSAURL: clientTimestamps.tsaURL)
                try await startRecordFirst(pending, recordDelivery: recordDelivery, identityID: identityID) {
                    // The PDF's name and the delivered file are written once the client output is signed.
                    try e2eSignedRow(id: pending.recordID, attestation: pending.attestation,
                                     qualifiedReport: signedReport, documentPageCount: documentPageCount,
                                     original: original, newDocument: newDocument,
                                     containerDocumentName: containerDocumentName,
                                     fingerprint: pending.fingerprint, recordXML: recordDelivery.recordXML,
                                     conversionTime: conversionTime, pdfFileName: nil, deliveredFileName: nil,
                                     mode: pending.mode, formPack: formPack, clientOutput: clientOutput)
                }
                return
            }

            let output = try await signE2EClientOutput(
                newDocument: newDocument,
                containerDocumentName: containerDocumentName,
                containerFiles: containerFiles,
                appendedClause: appendedClause,
                identityID: identityID,
                stamps: clientTimestamps.stamps,
                tsaURL: clientTimestamps.tsaURL,
                timestampServers: clientTimestamps.servers,
                prefixChangedMessage: Self.singlePDFPrefixChangedMessage)
            let signed = output.signed
            if let number = signedAttestation.evidenceNumber {
                evidenceNumberPool.remove(number)
            }
            saveProfileFromForm()

            analysisProgressText = "Ukladám a zapisujem do evidencie…"
            let deliveredTarget = try Self.deliverE2EClientOutput(output, singlePDFTarget: singlePDFTarget,
                                                                  directory: directory,
                                                                  containerDocumentName: containerDocumentName)
            outputDirectory = directory

            var record = try e2eSignedRow(id: currentRecordID, attestation: signedAttestation,
                                          qualifiedReport: signedReport, documentPageCount: documentPageCount,
                                          original: original, newDocument: newDocument,
                                          containerDocumentName: containerDocumentName,
                                          fingerprint: Self.hex(model.newDocument.sha256),
                                          recordXML: recordDelivery.recordXML, conversionTime: conversionTime,
                                          pdfFileName: containerDocumentName,
                                          deliveredFileName: deliveredTarget.lastPathComponent,
                                          mode: signedAttestation.evidenceNumberMode ?? ezzkMode,
                                          formPack: formPack, clientOutput: clientOutput)
            record.deliveredToFallbackFolder = ConversionOutputNaming.deliveredToFallback(
                outputDirectory: directory, fallback: settingsStore.outputDirectory, sourceURL: sourceURL)

            let rowID = record.id
            let held = settingsStore.statusChecker.hold(rowID)
            evidenceStore.upsert(record)
            do {
                defer { if held { settingsStore.statusChecker.release(rowID) } }
                analysisProgressText = "Podpisujem záznam o konverzii…"
                do {
                    let signedRecord = try await middlewareInput.during(asksEIDForBOK) {
                        try await signingProvider.sign(SigningRequest(
                            pdfData: recordDelivery.recordXDCF,
                            identityID: identityID,
                            includeTimestamp: timestamps.stamps,
                            tsaURL: timestamps.tsaURL,
                            pin: signingPIN.isEmpty ? nil : signingPIN,
                            filename: recordDelivery.entryName,
                            timestampServers: timestamps.servers,
                            signsAsRecordContainer: true))
                    }
                    guard let recordASiC = signedRecord.asicData else {
                        throw SigningError.signingFailed("Podpis záznamu nevrátil kontajner ASiC-E.")
                    }
                    let recordCheck = ASiCEContainerVerifier().verify(recordASiC)
                    guard recordCheck.isValid else {
                        throw ComplianceValidationError(domain: "Kontajner záznamu o konverzii", issues: recordCheck.issues)
                    }
                    record.recordContainerPath = try evidenceStore.storeRecordContainer(recordASiC, for: record.id)
                } catch {
                    record.status = .recordUnsigned
                    record.ezzkResultDescription = error.localizedDescription
                    evidenceStore.upsert(record)
                    submissionStatus = .recordUnsigned
                    lastError = Self.recordUnsignedMessage(error)
                    result = signed
                    step = .done
                    return
                }
                evidenceStore.upsert(record)
            }

            analysisProgressText = "Odosielam záznam do EZZK…"
            await sendRecord(record.id)
            result = signed
            step = .done
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// The refusal of an authorization record 1.2 cannot name, in the builder's own words, with
    /// what the advocate can do: verify again when a trusted list did not load (the qualification
    /// may then be decided), else, while the 1. 1. 2027 order is only previewed, convert in
    /// today's order. A qualification DSS cannot decide is not changed by verifying again.
    static func e2eUndeterminedQualificationMessage(_ authorization: ElectronicOriginal.Authorization,
                                                    now: Date = Date()) -> String {
        let base = E2EDeliveryBuilder.Failure.unmappableAuthorization(signer: authorization.signerName)
            .errorDescription ?? ""
        if authorization.trustedListUnavailable {
            return base + " Nenačítal sa dôveryhodný zoznam, preto skúste overenie znova."
        }
        if now < ZakoRegime.recordFirstFrom {
            return base + " Do 31. 12. 2026 ho môžete konvertovať doterajším postupom: vypnite „Postup od 1. 1. 2027 vopred“ v Nastaveniach (EZZK)."
        }
        return base
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// The `.signed` register row of an E→E conversion, with the verification evidence stored
    /// beside it (the qualified service's report when attached, else Chevron7's ETSI report).
    /// Built only from the values the forms were rendered from, never from the live session.
    private func e2eSignedRow(id: UUID, attestation: AttestationData, qualifiedReport: QualifiedValidationReport?,
                              documentPageCount: Int?,
                              original: ElectronicOriginal, newDocument: Data, containerDocumentName: String,
                              fingerprint: String, recordXML: String, conversionTime: Date,
                              pdfFileName: String?, deliveredFileName: String?, mode: AppSettings.EZZKMode,
                              formPack: ConversionFormPack,
                              clientOutput: AppSettings.ZakoClientOutput) throws -> EvidenceRecord {
        var record = EvidenceRecord(
            id: id,
            status: .signed,
            direction: .electronicToElectronic,
            originalName: attestation.originalDocumentName,
            newDocumentName: containerDocumentName,
            evidenceNumber: attestation.evidenceNumber,
            fingerprintSHA256Hex: fingerprint,
            attestationXML: recordXML,
            conversionTime: conversionTime,
            performingPersonName: attestation.performingPerson.fullName,
            securityElementCount: 0,
            totalPages: original.kind == .asicEMultiple
                ? PDFDocument(data: newDocument)?.pageCount ?? 0
                : documentPageCount ?? 0,
            totalSheets: 0,
            pdfFileName: pdfFileName,
            deliveredFileName: deliveredFileName,
            formPack: FormPackStamp(pack: formPack),
            ezzkMode: mode,
            evidenceNumberAllocatedAt: attestation.evidenceNumberAllocatedAt,
            clientOutput: clientOutput,
            // Revision 1 of the one PDF is the fingerprinted new document: a reader cuts it here.
            revisionOneLength: clientOutput == .singlePDF ? newDocument.count : nil)
        if let qualifiedReport {
            record.validationEvidencePath = try evidenceStore.storeValidationEvidence(
                qualifiedReport.data, fileExtension: qualifiedReport.fileExtension, for: record.id)
            record.validationEvidenceSource = "Kvalifikovaná služba validácie: \(qualifiedReport.sealSubject)"
        } else {
            record.validationEvidencePath = try evidenceStore.storeValidationEvidence(
                original.evidence.etsiReport, fileExtension: "xml", for: record.id)
            record.validationEvidenceSource = "Chevron7 (DSS \(original.evidence.dssVersion))"
        }
        return record
    }

    /// The client output of an E→E conversion, signed the same way in both orders: the one PDF
    /// with the clause appended (PAdES), or the new document and the clause XDCF as data objects
    /// of one ASiC-E (a kept PDF/A goes in with the client's signatures, wrapped by the engine).
    func signE2EClientOutput(newDocument: Data, containerDocumentName: String,
                             containerFiles: [ASiCEPackager.Entry], appendedClause: AppendedClause?,
                             identityID: String, stamps: Bool, tsaURL: String?, timestampServers: [String]?,
                             prefixChangedMessage: String) async throws -> (signed: SignedConversionResult, asic: Data?) {
        if let appendedClause {
            // The engine appends the clause to the PDF/A and signs the whole as PAdES.
            let signed = try await middlewareInput.during(asksEIDForBOK) {
                try await signingProvider.sign(SigningRequest(
                    pdfData: newDocument,
                    identityID: identityID,
                    includeTimestamp: stamps,
                    tsaURL: tsaURL,
                    outputFormat: .embeddedPAdES,
                    pin: signingPIN.isEmpty ? nil : signingPIN,
                    filename: containerDocumentName,
                    timestampServers: timestampServers,
                    appendedClause: appendedClause))
            }
            // The clause fingerprints the new document, so the signed file must begin with
            // exactly those bytes (revision 1) and carry the clause and signature after them.
            guard Self.singlePDFKeepsSource(signed, source: newDocument) else {
                throw SigningError.signingFailed(prefixChangedMessage)
            }
            return (signed, nil)
        }
        let signed = try await middlewareInput.during(asksEIDForBOK) {
            try await signingProvider.sign(SigningRequest(
                pdfData: newDocument,
                identityID: identityID,
                includeTimestamp: stamps,
                tsaURL: tsaURL,
                pin: signingPIN.isEmpty ? nil : signingPIN,
                extraFiles: containerFiles,
                filename: containerDocumentName,
                signsExtraFilesAsDataObjects: true,
                timestampServers: timestampServers))
        }
        guard let container = signed.asicData else {
            throw SigningError.signingFailed("Podpis nevrátil kontajner ASiC-E.")
        }
        let containerCheck = ASiCEContainerVerifier().verify(container)
        guard containerCheck.isValid else {
            throw ComplianceValidationError(domain: "ASiC-E kontajner", issues: containerCheck.issues)
        }
        return (signed, container)
    }

    /// Writes a signed E→E client output into `directory` and returns where it went: the one PDF
    /// at its fixed name (beside it under a unique name should a file have taken it meanwhile,
    /// never replacing it), the container under a unique `.asice` name.
    static func deliverE2EClientOutput(_ output: (signed: SignedConversionResult, asic: Data?),
                                       singlePDFTarget: URL?, directory: URL,
                                       containerDocumentName: String) throws -> URL {
        if let singlePDFTarget {
            return try writeWithoutOverwriting(output.signed.pdfData, preferred: singlePDFTarget)
        }
        guard let asic = output.asic else {
            throw SigningError.signingFailed("Podpis nevrátil kontajner ASiC-E.")
        }
        let target = ConversionOutputNaming.uniqueURL(
            in: directory,
            fileName: ConversionOutputNaming.asicFileName(pdfFileName: containerDocumentName))
        try asic.write(to: target, options: [.atomic])
        return target
    }

    static let rasterOfferMessage = "Prevod do PDF/A nevytvoril platné PDF/A (zvyčajne pre písma, ktoré dokument nevkladá). Môžete použiť rastrový PDF/A: strany sa uložia ako obrázky a text sa nebude dať označiť."
    static let e2eLogger = Logger(subsystem: "app.slovensko.chevron7", category: "ZaKo")

    /// veraPDF's rules behind a refused PDF/A-3b check of the appended clause, paths removed,
    /// under the ZaKo category (`log show --predicate 'category == "ZaKo"'`). Returns what it logged.
    @discardableResult
    static func logPDFACheckFailure(_ lines: [String]) -> [String] {
        let loggable = EngineDiagnosticText.loggableLines(lines.joined(separator: "\n"))
        for line in loggable {
            e2eLogger.error("PDF/A-3b check of the clause failed: \(line, privacy: .public)")
        }
        return loggable
    }

    /// The clause and the record (in `recordForm`) rendered and schema-validated with a
    /// placeholder number and the Mac's clock: nil when both pass, else the advice for the advocate.
    func dryRunE2EForms(original: ElectronicOriginal, newDocument: Data,
                        containerDocumentName: String, deliveredAsSinglePDF: Bool = false,
                        recordForm: OfficialForm = .recordE2E_1_0) -> E2EFormIssue? {
        var draft = attestation
        draft.evidenceNumber = "0000-000000-0"
        draft.conversionExecutionDateTime = Date()
        do {
            let model = try E2EFormModel.make(original: original, attestation: draft,
                                              newDocumentName: containerDocumentName, newDocumentData: newDocument,
                                              usedDevice: draft.usedDeviceDescription,
                                              qualifiedReport: qualifiedReport?.data,
                                              deliveredAsSinglePDF: deliveredAsSinglePDF)
            let builder = E2EDeliveryBuilder()
            _ = try builder.clause(model)
            _ = try builder.record(model, form: recordForm)
            return nil
        } catch {
            return E2EFormIssue.from(error)
        }
    }

    /// The timestamp authorities of a ZaKo signature: in Demo the switch and the chosen
    /// authority, outside Demo the built-in qualified ones, Sectigo first and BOSA last for
    /// XAdES, BOSA first for PAdES (`signsPAdES`, the one PDF).
    func zakoTimestampChoice(signsPAdES: Bool = false) throws -> (stamps: Bool, servers: [String]?, tsaURL: String?) {
        let stamps = usesQualifiedTimestamp
        if settingsStore.ezzkAccountController.isDemoMode {
            if stamps, settings.selectedTSAURL.trimmingCharacters(in: .whitespaces).isEmpty {
                throw SigningError.timestampFailed
            }
            return (stamps, nil, stamps ? settings.timestampAuthority(signsXAdES: !signsPAdES).url : nil)
        }
        // A PAdES signature (the one PDF) keeps BOSA first, which slovensko.sk sees in PAdES;
        // XAdES puts Sectigo first because slovensko.sk does not see a BOSA timestamp there.
        let qualified = (signsPAdES ? TimestampAuthority.zakoPAdESQualifiedURLs
                                    : TimestampAuthority.zakoQualifiedURLs).map(\.absoluteString)
        guard let first = qualified.first else { throw SigningError.timestampFailed }
        return (stamps, qualified, first)
    }
}
