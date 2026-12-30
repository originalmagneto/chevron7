// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import PDFKit
import SwiftUI
import Chevron7Kit

@MainActor
@Observable
final class ZakoSessionStore {
    enum Step: Int, CaseIterable { case intake = 0, analysis = 1, attestation = 2, authorize = 3, done = 4, verification = 5 }

    var step: Step = .intake {
        // The finished conversion's reviews already help with the next document.
        didSet { if step == .done, oldValue != .done { learnFromReviewedPages() } }
    }
    /// Paper to electronic (scan, analysis) or electronic to electronic (verification of the
    /// client's signatures); chosen at intake and kept for the app run.
    var direction: ConversionDirection = .paperToElectronic
    /// E→E: the original read from its bytes and the engine's evidence (`ZakoE2EFlow.swift`).
    var electronicOriginal: ElectronicOriginal?
    var e2eDecision: E2EVerificationGate.Decision?
    var isVerifying = false
    var verificationError: String?
    var undeterminedConfirmed = false
    var qualifiedReport: QualifiedValidationReport?
    var qualifiedReportConfirmed = false
    var qualifiedReportError: String?
    /// E→E: veraPDF refused the vector conversion; the advocate may approve the raster one.
    var rasterConversionOffered = false
    var rasterConversionApproved = false
    /// E→E conversion of a PDF that may not stay byte for byte; tests replace the engine.
    @ObservationIgnored var pdfaFromSignedRunner = PdfaFromSignedRunner()
    var sourceURL: URL?
    var document: PDFDocument?
    var documentData: Data? {
        didSet { cachedTrainingDigest = nil }
    }
    @ObservationIgnored private var cachedTrainingDigest: String?
    let exampleBank: ExampleBank
    /// What the detection learned from the pages reviewed in full.
    let regionModels: RegionModelStore
    @ObservationIgnored private(set) var regionLearning: Task<Void, Never>?
    /// Reviewed pages read so far while the learning runs.
    private(set) var regionLearningProgress: (done: Int, total: Int)?
    /// Whether the suggestions shown come from the learned detection; nil without an analysis.
    private(set) var analysisUsedLearning: Bool?
    private(set) var learnedDetectionIsReady = false
    /// The learning finished after this document was analysed.
    var offersAnalysisWithLearning: Bool { analysisUsedLearning == false && learnedDetectionIsReady && !isAnalyzing }
    var bankRecorderFactory: (ExampleBank, String) -> ExampleBankRecorder = { bank, version in
        ExampleBankRecorder(bank: bank, detectorVersion: version)
    }
    private var learnedSourceCache: (id: String, source: LearnedCandidateSource)?
    var detectionPipelineFactory: (AppSettings, ExampleBank) -> DetectionPipeline = { settings, bank in
        ZakoSessionStore.buildPipeline(settings: settings, bank: bank)
    }
    private(set) var detectorIdentifier: String = LayeredDetectionProvider(
        classifier: TwoStageClassifier(primary: NoOpClassifier(), secondary: nil)).identifier
    private var bankWork: Task<Void, Never>?

    // Only the most recent unstarted correction can be replaced. The task still
    // waits its turn, so earlier invalidations and removals keep their order.
    private final class CropEdit {
        var superseded = false
    }
    @ObservationIgnored private var adjustingBox = false
    @ObservationIgnored private var queuedCrop: (id: UUID, record: UUID, document: PDFDocument, data: Data, edit: CropEdit)?
    private var resettingSecurityReview = false
    private var blankPagesWithConfirmedElements: Set<Int> = []
    private var bankWarningShown = false
    var analysis: DocumentAnalysis = .empty()
    var securityElements: [SecurityElement] = [] {
        didSet { securityElementsChanged(from: oldValue) }
    }
    var reviewedNonEmptyPages: Set<Int> = []
    var attestation = AttestationData()
    var sheetMethod: SheetCountingMethod = .duplexEstimate {
        didSet {
            if sheetMethod != oldValue { applySheetMethodChange() }
        }
    }

    var isAnalyzing = false
    var analysisProgressText = ""
    /// Text-rule suggestion for the clause's document kind, from embedded text
    /// or one scan OCR pass. Shown as a one-tap chip, never written without confirmation.
    var suggestedDocumentKind: String?

    enum AIVisionReadiness: Equatable, Sendable {
        case builtInOnly(mode: AppSettings.AIMode)
        case ready(provider: AppSettings.AIMode)
        case unavailable(provider: AppSettings.AIMode, reason: String)

        var message: String {
            switch self {
            case .builtInOnly:
                return "Používa sa iba vstavaná on-device detekcia."
            case .ready(let provider):
                return "Konfigurácia \(provider.rawValue) je pripravená."
            case .unavailable(let provider, let reason):
                return "LLM \(provider.rawValue) nie je dostupné: \(reason) Vstavaná detekcia zostáva aktívna."
            }
        }
    }

    var aiVisionReadiness: AIVisionReadiness {
        Self.aiVisionReadiness(for: settings)
    }

    var analysisWarning: String?

    /// Asked before the pages of a document leave this Mac: the AI mode in Settings names
    /// a server that is not this Mac (`remoteAIDestination`). The answer holds for this
    /// document only; the next one asks again.
    struct CloudConsentRequest: Equatable {
        let host: String
        let recallingReviewedPages: Bool
    }
    var cloudConsentRequest: CloudConsentRequest?
    @ObservationIgnored private var cloudConsent: (recordID: UUID, host: String, allowed: Bool)?

    /// The host that receives page images in the AI mode chosen in Settings, or nil when
    /// detection stays on this Mac (built-in, disabled, or a model on this Mac's loopback).
    static func remoteAIDestination(for settings: AppSettings) -> String? {
        guard case .ready = aiVisionReadiness(for: settings) else { return nil }
        let endpoint: String
        switch settings.aiMode {
        case .omlxLocal: endpoint = settings.omlxURL
        case .ollamaLocal: endpoint = settings.ollamaURL
        case .customAPIKey: endpoint = settings.openAICompatibleBaseURL
        case .builtInOnDevice, .disabled: return nil
        }
        guard let host = URL(string: endpoint)?.host(percentEncoded: false)?.lowercased(), !host.isEmpty
        else { return nil }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        let loopbackIPv4 = octets.count == 4 && !octets.contains(nil) && octets.first == 127
        let loopback = host == "localhost" || host.hasSuffix(".localhost")
            || host == "::1" || host == "[::1]" || loopbackIPv4
        return loopback ? nil : host
    }

    /// The person's answer to `cloudConsentRequest`, recorded at once (the alert's own
    /// dismissal must not count as a second answer); detection then runs, without the
    /// server when it was refused.
    @discardableResult
    func answerCloudConsent(allow: Bool) -> Task<Void, Never>? {
        guard let request = cloudConsentRequest else { return nil }
        cloudConsentRequest = nil
        cloudConsent = (currentRecordID, request.host, allow)
        return Task { await runAnalysis(recallingReviewedPages: request.recallingReviewedPages) }
    }

    var identities: [SigningIdentityInfo] = []
    var selectedIdentityID: String?
    var includeQualifiedTimestamp = true
    /// The QTS switch exists only in Demo. Outside Demo both ZaKo signatures (client container
    /// and record) always carry a timestamp from the built-in qualified authorities.
    var showsQualifiedTimestampToggle: Bool { settingsStore.ezzkAccountController.isDemoMode }
    /// Whether the ZaKo signatures get a timestamp: the switch in Demo, always outside it, and
    /// always with the engine, which refuses Baseline B for ordinary files.
    var usesQualifiedTimestamp: Bool {
        showsQualifiedTimestampToggle ? includeQualifiedTimestamp || signingProvider.alwaysAddsQualifiedTimestamp : true
    }
    var allowNonMandateOverride = false
    private var mandateOverrideIdentityID: String?
    /// Kept for the whole app run once typed (the owner's choice), only in memory; cleared
    /// when the card leaves the reader or the card refuses it, so it never reaches another card.
    var signingPIN = ""
    /// The card the reader reported last (`applyReaderIdentities`), to tell when it changes.
    @ObservationIgnored private var lastReaderCard: ZakoReaderCard?
    /// What CryptoTokenKit reports about the inserted card, read without a PIN.
    private(set) var mandateCardState: MandateCertificate.CardState = .noCard
    /// Reads `mandateCardState`; tests substitute it.
    var readMandateCardState: () -> MandateCertificate.CardState = { MandateCertificate.currentCardState() }
    /// Whether any reader slot holds a card (CryptoTokenKit slot state, no card session), or
    /// nil when the slots cannot be read. The app sets it; tests substitute it.
    var readerSlotsHaveCard: () async -> Bool? = { nil }
    /// Whether the drivers answered which card is in the reader since the identities were last
    /// cleared (launch or a new session). Until then an empty identity list means "not known yet",
    /// never "no card" (`cardReading`).
    private(set) var readerAnswered = false
    /// What the reader slots said last (`readerSlotsHaveCard`), or nil before the first read or
    /// when they cannot be read.
    private(set) var readerSlotsReportCard: Bool?
    /// The card step the view presents while a guarded action waits for it.
    var cardPrompt: ZakoCardPrompt?
    /// The action the card flow completes once the mandate certificate is confirmed.
    var pendingCardAction: ZakoCardAction?
    private var isRefreshingIdentities = false
    private(set) var isResolvingCertificate = false
    var certificateLoadError: String?
    private var lastCertificateLoadPIN: String?
    var evidenceNumberRequested = false
    var fetchingEvidenceNumber = false
    var evidenceNumberError: String?
    var externalSigningIsBusy: @MainActor () -> Bool = { false }
    var isAuthorizing = false
    private var reviewUpdatedAt: Date?

    var activeTool: SecurityElement.Kind?
    var previewPageIndex: Int = 0
    var lastDeletedElement: (SecurityElement, Int)?
    var selectedElementID: UUID?

    var snapper: any SegmentationSnapping = SegmentationSnapper()
    var snapAssetProgress: Double?
    var snapUnavailableReason: String?
    private var snapAssetsReady = false

    var validationErrors: [AttestationValidationError] = []
    var preflightErrors: [AttestationValidationError] = []
    var result: SignedConversionResult?
    /// The row state `lastError` describes (the last send, verify or signing outcome).
    var submissionStatus: EvidenceRecord.Status?
    var outputDirectory: URL?
    private var unregisteredDelivery: URL?
    /// The file the client got (the ASiC-E, the one PDF, or the PDF/A on the phone route; rows from
    /// before the single output name only the PDF/A), never the evidence record. Nil before the delivery.
    var deliveredFile: URL? {
        guard let outputDirectory else { return nil }
        if let unregisteredDelivery { return unregisteredDelivery }
        let record = evidenceStore.record(id: currentRecordID)
        return outputDirectory.appendingPathComponent(
            record?.deliveredFileName ?? record?.pdfFileName
                ?? ConversionOutputNaming.pdfFileName(
                    originalDocumentName: attestation.originalDocumentName,
                    requestedDocumentName: attestation.newDocumentName))
    }
    var lastError: String?
    let mobileSigning: MobileSigningCoordinator
    private(set) var isAuthorizingViaMobile = false
    /// The record-first conversion this session works on (`ZakoRecordFirstFlow.swift`), kept in
    /// `RecordFirstPendingStore` so it outlives a new document and an app restart. A new document
    /// only detaches it: the background watcher goes on, and the advocate opens it again from the
    /// notification, the sidebar or the Register (`openPendingConversion`).
    var attachedPendingID: UUID?
    /// The record-first conversion whose record is signed but whose client output is not.
    /// "Dokončiť konverziu" resumes it.
    var recordFirstPending: RecordFirstPending? {
        attachedPendingID.flatMap { settingsStore.recordFirstPendingStore.pending(id: $0) }
    }
    /// The session holds a pending conversion opened from the store rather than one it ran
    /// itself: its form and original are not on screen, so it signs the stored files as they are.
    var isLoadedPendingConversion = false
    /// Set when the pending conversion could not be written to disk; it is kept in memory.
    var recordFirstPersistWarning: String?
    /// Asked for permission when a conversion first waits in the background.
    @ObservationIgnored weak var recordFirstNotifier: RecordFirstNotifying?
    /// Tests script the lookup; the app asks the status checker (`verify(id:)`).
    @ObservationIgnored var recordFirstLookup: ((UUID) async -> EZZKStatusChecker.RowResult)?

    static let mobileMandateRefusalMessage =
        "Podpis z mobilu nebol vytvorený mandátnym certifikátom. Zaručená konverzia vyžaduje mandátny certifikát advokáta, konverzia nebola autorizovaná a do evidencie sa nič nezapísalo."

    /// Signing the record, checking its container or storing it in the register failed:
    /// the client outputs exist, nothing was sent.
    static func recordUnsignedMessage(_ error: Error) -> String {
        if (error as? SigningError) == .signatureOutcomeUnknown {
            return "Dokumenty pre klienta sú podpísané a uložené. Podpis záznamu o konverzii sa nepodarilo potvrdiť. Do EZZK sa nič neodoslalo. Podpis neopakujte, kým neoveríte výsledok."
        }
        return "Dokumenty pre klienta sú podpísané a uložené, ale záznam o konverzii sa nepodarilo podpísať alebo uložiť: \(error.localizedDescription) Do EZZK sa nič neodoslalo. Záznam podpíšte znova novou konverziou; opakovaný podpis z Registra príde neskôr."
    }

    static let recordFromOtherModeMessage = EZZKStatusChecker.recordFromOtherModeMessage

    /// The engine returned a one-PDF output whose first revision is not the fingerprinted PDF/A.
    static let singlePDFPrefixChangedMessage =
        "Podpísaný PDF nezačína nezmenenou konvertovanou listinou, ktorej odtlačok obsahuje doložka. Nič sa neuložilo ani neodoslalo; skúste autorizáciu znova."

    /// One PDF: the signed file must begin with exactly the fingerprinted PDF/A (revision 1) and
    /// carry the clause and the signature after it, with no container beside it.
    static func singlePDFKeepsSource(_ signed: SignedConversionResult, source: Data) -> Bool {
        signed.asicData == nil
            && signed.pdfData.count > source.count
            && signed.pdfData.prefix(source.count) == source
    }

    /// Writes `data` at `preferred`, or under `ConversionOutputNaming.uniqueURL` of that name when
    /// a file holds it, and never replaces an existing file: the bytes go to a temporary file in
    /// the same folder first, which is then moved, and a move never overwrites.
    static func writeWithoutOverwriting(_ data: Data, preferred: URL,
                                        fileManager: FileManager = .default,
                                        beforeMove: (URL) throws -> Void = { _ in }) throws -> URL {
        let directory = preferred.deletingLastPathComponent()
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).chevron7-tmp")
        try data.write(to: staging, options: [.withoutOverwriting])
        defer { try? fileManager.removeItem(at: staging) }
        var target = preferred
        for _ in 0..<8 {
            try beforeMove(target)
            do {
                try fileManager.moveItem(at: staging, to: target)
                return target
            } catch CocoaError.fileWriteFileExists {
                target = ConversionOutputNaming.uniqueURL(in: directory, fileName: preferred.lastPathComponent,
                                                          fileManager: fileManager)
            }
        }
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
    }

    static let mobileOutsideDemoMessage =
        "Zaručenú konverziu s EZZK podpisujte kartou SAK. Podpis z mobilu je zatiaľ dostupný iba v skúšobnom režime EZZK (lokálne, bez zápisu do evidencie)."

    var isMobileSigningAvailable: Bool {
        settings.mobileSigningEnabled && !signingProviderIsDemo && settingsStore.ezzkAccountController.isDemoMode
    }

    /// Why the phone cannot authorize: the one PDF is signed with a card only, and the order of
    /// 1. 1. 2029 signs the record first, which the phone cannot. Nil when it may. The view
    /// disables the phone button with this text; `authorizeAndSign` refuses on its own too.
    var mobileRefusalForClientOutput: String? {
        if settings.zakoClientOutput == .singlePDF { return ZakoSinglePDFDelivery.mobileRefusal }
        if isRecordFirstOrder {
            return Self.recordFirstMobileMessage
        }
        return nil
    }

    /// The reason under the phone button while it is shown and off: macOS shows no help tag on
    /// a disabled button, so the authorize step says it as text. Nil when the button is live or hidden.
    var mobileButtonRefusalNote: String? {
        guard isMobileSigningAvailable, direction != .electronicToElectronic else { return nil }
        return mobileRefusalForClientOutput
    }

    /// Why Ostrá evidencia does not offer the one-PDF output yet (`SinglePDFProductionPolicy`);
    /// nil in every other mode. The authorize step shows it under the output picker.
    var singlePDFProductionRefusal: String? {
        settingsStore.ezzkAccountController.mode == .production && !SinglePDFProductionPolicy.enabled
            ? SinglePDFProductionPolicy.refusalMessage : nil
    }

    /// True when the user turned mobile signing on but the phone path is unavailable because
    /// EZZK is outside Demo mode: the button (`isMobileSigningAvailable`) hides in that case, so
    /// the view shows this notice instead of nothing.
    var showsMobileOutsideDemoNotice: Bool {
        Self.showsMobileOutsideDemoNotice(mobileEnabled: settings.mobileSigningEnabled,
                                          ezzkDemo: settingsStore.ezzkAccountController.isDemoMode,
                                          direction: direction,
                                          phoneRefused: mobileRefusalForClientOutput != nil)
    }

    /// The notice says the phone works in Demo only, so it shows only where Demo would offer
    /// the phone at all: never for E→E (no phone button in any mode), the order of 1. 1. 2029
    /// or the one PDF (both refuse the phone in every mode).
    nonisolated static func showsMobileOutsideDemoNotice(mobileEnabled: Bool, ezzkDemo: Bool,
                                                         direction: ConversionDirection,
                                                         phoneRefused: Bool) -> Bool {
        mobileEnabled && !ezzkDemo && direction != .electronicToElectronic && !phoneRefused
    }

    /// Preflight for the mobile path: the certificate is known only after the phone
    /// signs, so identity and mandate checks move to the post-signature refusal.
    var isMobilePreflightComplete: Bool {
        let result = AttestationPreflight.evaluate(
            attestation,
            securityElements: securityElements,
            hasSelectedIdentity: true,
            mandateRequirementSatisfied: true,
            inputSignatureInspection: inputSignatureInspection,
            unreviewedNonEmptyPages: unreviewedNonEmptyPages, documentPageCount: analysis.totalPages)
        return result.errors.allSatisfy { $0 == .missingEvidenceNumber } && result.unreviewedNonEmptyPages.isEmpty
            && preflightErrors.isEmpty
    }
    var serverTimeUsed: Date?
    var inputSignatureInspection = InputSignatureInspectionResult.unavailable(
        detail: "Kontrola podpisov ešte neprebehla.")

    var isPreflightComplete: Bool {
        let result = AttestationPreflight.evaluate(
            attestation,
            securityElements: securityElements,
            hasSelectedIdentity: selectedIdentityID != nil,
            mandateRequirementSatisfied: mandateRequirementSatisfied
                || hasValidMandateOverride
                || isCertificateTypePending,
            inputSignatureInspection: inputSignatureInspection,
            unreviewedNonEmptyPages: unreviewedNonEmptyPages, documentPageCount: analysis.totalPages)
        return result.isComplete && preflightErrors.isEmpty && evidenceNumberError == nil
    }
    var hasUnresolvedPreflightErrors: Bool {
        !AttestationPreflight.evaluate(
            attestation,
            securityElements: securityElements,
            hasSelectedIdentity: selectedIdentityID != nil,
            mandateRequirementSatisfied: mandateRequirementSatisfied,
            inputSignatureInspection: inputSignatureInspection,
            unreviewedNonEmptyPages: unreviewedNonEmptyPages, documentPageCount: analysis.totalPages
        ).errors.filter { $0 != .missingEvidenceNumber }.isEmpty
    }

    /// No number yet, or one this conversion may not use (another EZZK mode, or allocated on
    /// an earlier Bratislava day, after which EZZK no longer holds it).
    var needsFreshEvidenceNumber: Bool {
        guard let number = attestation.evidenceNumber, !number.isEmpty else { return true }
        if evidenceNumberModeError != nil { return true }
        return !EZZKEvidenceNumberPolicy.isUsable(allocatedAt: attestation.evidenceNumberAllocatedAt, at: localNow())
    }

    var pendingSecurityElementCount: Int {
        securityElements.filter { $0.reviewState == .pending }.count
    }

    var confirmedSecurityElements: [SecurityElement] {
        securityElements.filter { $0.reviewState == .confirmed }
    }

    var securityReviewStamp: SecurityReviewStamp {
        SecurityReviewStamp(
            checkedNonEmptyPageIndices: Array(reviewedNonEmptyPages),
            confirmedElementCount: confirmedSecurityElements.count,
            rejectedElementCount: securityElements.filter { $0.reviewState == .rejected }.count,
            elementDecisions: securityElements.map {
                SecurityReviewElement(id: $0.id, state: $0.reviewState,
                                      kind: $0.kind, pageIndex: $0.pageIndex,
                                      boundingBox: $0.boundingBox, observation: $0.observation,
                                      verbalDescription: $0.verbalDescription, originalLocation: $0.originalLocation,
                                      newDocumentPageIndex: $0.newDocumentPageIndex)
            },
            detectorIdentifier: detectorIdentifier,
            reviewedAt: reviewUpdatedAt ?? Date(), noElementsConfirmed: attestation.noSecurityElementsConfirmed)
    }

    var unreviewedNonEmptyPages: [Int] {
        analysis.pageAnalyses
            .filter { !$0.isEmpty && !reviewedNonEmptyPages.contains($0.pageIndex) }
            .map(\.pageIndex)
    }

    let settingsStore: AppSettingsStore
    var settings: AppSettings { settingsStore.settings }
    let pdfaConverter: PDFAConverter
    let embeddedFileService: EmbeddedFileService
    let formPackRepository: FormPackRepository
    private(set) var selectedFormPack: ConversionFormPack
    var ezzkService: any EZZKServicing { settingsStore.ezzkService }
    /// The refusal for a number obtained in another EZZK mode than the one now selected,
    /// or nil. Purely local: it never calls EZZK.
    var evidenceNumberModeError: String? {
        guard attestation.evidenceNumber != nil,
              !EZZKEvidenceNumberPolicy.isFromCurrentMode(
                  numberMode: attestation.evidenceNumberMode,
                  currentMode: settingsStore.ezzkAccountController.mode) else { return nil }
        return EZZKError.evidenceNumberFromOtherMode.errorDescription
    }
    /// A warning, not a blocker: EZZK reports a record whose person differs from the account.
    var ezzkIdentityWarning: String? {
        guard !settingsStore.ezzkAccountController.isDemoMode else { return nil }
        return EZZKEvidenceNumberPolicy.identityMismatch(
            clausePerson: attestation.performingPerson,
            accountName: settings.ezzkPersonName,
            accountICO: settings.ezzkICO)
    }
    var signingProvider: any QualifiedSigningProviding { settingsStore.signingProvider }
    var evidenceStore: LocalEvidenceStore { settingsStore.evidenceStore }
    var evidenceNumberPool: EvidenceNumberPool { settingsStore.evidenceNumberPool }

    private var evidenceRequestID: UUID?
    /// Moves the keyboard to the eID client's BOK window while the engine waits for it.
    @ObservationIgnored var middlewareInput: any MiddlewareInputHandoff = EIDKeyboardHandoff.shared
    /// Renders the clause's readable pages for the one-PDF output; tests stub it.
    @ObservationIgnored var clausePageRenderer: any ClausePageRendering = ClausePresentationRenderer()
    /// The 2027 order checks the appended clause for PDF/A-3b before the record is signed;
    /// tests replace the engine.
    @ObservationIgnored var pdfClauseCheckRunner = PdfClauseCheckRunner()
    var sourceAccessIsActive = false
    var outputDirectoryOverride: URL?
    var sourceNameOverride: String?
    var profilePersister: ((AdvocateProfile) -> Void)?
    private(set) var currentRecordID = UUID()

    /// The local clock only estimates the regime. EZZK supplies the actual conversion time.
    let localNow: () -> Date

    init(settingsStore: AppSettingsStore,
         formPackRepository: FormPackRepository = FormPackRepository(),
         exampleBank: ExampleBank? = nil,
         mobileSigning: MobileSigningCoordinator? = nil,
         localNow: @escaping () -> Date = Date.init) {
        self.localNow = localNow
        self.settingsStore = settingsStore
        self.mobileSigning = mobileSigning ?? MobileSigningCoordinator(settingsStore: settingsStore)
        self.pdfaConverter = PDFAConverter()
        self.embeddedFileService = EmbeddedFileService()
        self.formPackRepository = formPackRepository
        // A bank of its own on the settings store root, as before; the app passes the shared one.
        let bank = exampleBank ?? ExampleBank(directory: settingsStore.exampleBankDirectory)
        self.exampleBank = bank
        self.regionModels = RegionModelStore(bank: bank)
        self.selectedFormPack = formPackRepository.packs.first {
            $0.direction == .paperToElectronic && $0.isActive(at: Date())
        } ?? FormPackRepository.currentLegacyUnverified
        self.currentRecordID = UUID()
        self.profilePersister = { [weak settingsStore] profile in
            guard let settingsStore else { return }
            if let index = settingsStore.settings.profiles.firstIndex(where: { $0.id == profile.id }) {
                settingsStore.settings.profiles[index] = profile
            } else {
                settingsStore.settings.profiles.append(profile)
            }
            settingsStore.settings.activeProfileID = profile.id
        }
    }

    static func aiVisionReadiness(for settings: AppSettings) -> AIVisionReadiness {
        func validEndpoint(_ rawValue: String) -> Bool {
            guard let url = URL(string: rawValue.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  url.host != nil else {
                return false
            }
            return true
        }

        func missing(_ values: [(String, Bool)]) -> String? {
            values.first(where: { !$0.1 })?.0
        }

        switch settings.aiMode {
        case .builtInOnDevice, .disabled:
            return .builtInOnly(mode: settings.aiMode)
        case .omlxLocal:
            if let reason = missing([
                ("URL", validEndpoint(settings.omlxURL)),
                ("model", !settings.omlxModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ]) {
                return .unavailable(provider: .omlxLocal, reason: "Doplňte \(reason).")
            }
            return .ready(provider: .omlxLocal)
        case .ollamaLocal:
            if let reason = missing([
                ("URL", validEndpoint(settings.ollamaURL)),
                ("model", !settings.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ]) {
                return .unavailable(provider: .ollamaLocal, reason: "Doplňte \(reason).")
            }
            return .ready(provider: .ollamaLocal)
        case .customAPIKey:
            if let reason = missing([
                ("Base URL", validEndpoint(settings.openAICompatibleBaseURL)),
                ("model", !settings.openAICompatibleModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
                ("API kľúč v Kľúčenke", !(KeychainStore.load(account: "ai.apikey") ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ]) {
                return .unavailable(provider: .customAPIKey, reason: "Doplňte \(reason).")
            }
            return .ready(provider: .customAPIKey)
        }
    }

    /// The registry's active model, loaded once per model id. A missing or
    /// unloadable model means detection runs without the learned source:
    /// detection must never break because of an optional stage.
    private func loadActiveLearnedSource() async -> LearnedCandidateSource? {
        let bankDir = await exampleBank.directory
        let registry = ModelRegistry(root: ModelRegistry.modelsDirectory(in: bankDir))
        guard let id = try? registry.activeModelID() else { return nil }
        if let cached = learnedSourceCache, cached.id == id { return cached.source }
        guard let model = try? LearnedModelLoader.load(at: registry.activeCompiledURL()) else { return nil }
        let source = LearnedCandidateSource(modelID: id,
                                            predict: LearnedCandidateSource.coreMLPredictor(model: model))
        learnedSourceCache = (id, source)
        return source
    }

    /// Learns from the reviewed pages in the background once their recording is done, so
    /// the next document profits. Does nothing when no review was added since.
    func learnFromReviewedPages() {
        guard settings.learnFromReviews, regionLearning == nil,
              !DetectorTrainer.refuseStart(thermalState: ProcessInfo.processInfo.thermalState) else { return }
        regionLearning = Task { [weak self, regionModels] in
            await self?.waitForBankWrites()
            await Task.detached(priority: .utility) {
                _ = try? await regionModels.refresh { done, total in
                    Task { @MainActor in
                        guard let self, self.regionLearning != nil else { return }
                        self.regionLearningProgress = (done, total)
                    }
                }
            }.value
            let ready = await regionModels.active() != nil
            self?.learnedDetectionIsReady = ready
            self?.regionLearning = nil
            self?.regionLearningProgress = nil
        }
    }

    /// Drops the cached source so the next analysis picks up a newly
    /// promoted or rolled-back model.
    func forgetLearnedSourceCache() { learnedSourceCache = nil }

    static func buildPipeline(settings: AppSettings, bank: ExampleBank) -> DetectionPipeline {
        let llmProvider: (any SecurityElementsProviding)?
        switch settings.aiMode {
        case .omlxLocal:
            if case .ready = aiVisionReadiness(for: settings),
               let endpoint = URL(string: settings.omlxURL) {
                llmProvider = OpenAIVisionProvider(
                    baseURL: endpoint,
                    model: settings.omlxModel,
                    apiKey: "",
                    promptOverride: settings.aiPrompt)
            } else {
                llmProvider = nil
            }
        case .ollamaLocal:
            if case .ready = aiVisionReadiness(for: settings),
               let endpoint = URL(string: settings.ollamaURL) {
                llmProvider = OllamaVisionProvider(
                    endpoint: endpoint,
                    model: settings.ollamaModel,
                    promptOverride: settings.aiPrompt)
            } else {
                llmProvider = nil
            }
        case .customAPIKey:
            if case .ready = aiVisionReadiness(for: settings),
               let apiKey = KeychainStore.load(account: "ai.apikey"),
               let baseURL = URL(string: settings.openAICompatibleBaseURL) {
                llmProvider = OpenAIVisionProvider(
                    baseURL: baseURL,
                    model: settings.openAICompatibleModel,
                    apiKey: apiKey,
                    promptOverride: settings.aiPrompt)
            } else {
                llmProvider = nil
            }
        case .builtInOnDevice, .disabled:
            llmProvider = nil
        }
        let layered = LayeredDetectionProvider.makeDefault(bank: bank, useFoundationModel: settings.useFoundationModelClassifier)
        return DetectionPipeline(builtin: layered, llmProvider: llmProvider)
    }

    var effectiveSheetCount: Int { attestation.numberOfSheets }

    /// A scan from an iPhone or iPad (Continuity Camera): it has no file of its own, so it
    /// is kept as "Sken z iPhonu.pdf" in a temporary folder and opens like a chosen PDF.
    func importScan(pdfData: Data) async {
        guard let url = DroppedFileURL.temporaryFile(named: "Sken z iPhonu.pdf") else {
            lastError = "Sken sa nepodarilo uložiť."
            return
        }
        do {
            try pdfData.write(to: url)
        } catch {
            lastError = "Sken sa nepodarilo uložiť: \(error.localizedDescription)"
            return
        }
        await loadDocument(at: url)
    }

    func loadDocument(at url: URL,
                      outputDirectory: URL? = nil,
                      sourceName: String? = nil) async {
        lastError = nil
        resetSession(keepingProfile: true)
        sourceAccessIsActive = url.startAccessingSecurityScopedResource()
        outputDirectoryOverride = outputDirectory
        sourceNameOverride = sourceName

        let document: PDFDocument?
        if url.pathExtension.lowercased() == "asice",
           let data = try? Data(contentsOf: url),
           let pdfData = ASiCEContainerVerifier.extractPDFData(data) {
            document = PDFDocument(data: pdfData)
        } else {
            document = PDFDocument(url: url)
        }
        guard let document else {
            if sourceAccessIsActive {
                url.stopAccessingSecurityScopedResource()
                sourceAccessIsActive = false
            }
            lastError = "Súbor sa nepodarilo otvoriť ako PDF."
            return
        }
        self.document = document
        self.documentData = (try? Data(contentsOf: url)).flatMap {
            url.pathExtension.lowercased() == "asice" ? ASiCEContainerVerifier.extractPDFData($0) : $0
        }
        self.sourceURL = url
        step = .analysis
        await runAnalysis(recallingReviewedPages: true)
    }

    /// Detects security elements on the loaded document. Opening a document
    /// recalls its complete page reviews from the example bank in place of fresh
    /// detection on those pages; "Znova analyzovať AI" asks the detector again.
    func runAnalysis(recallingReviewedPages: Bool = false) async {
        guard let document else { return }
        let analysisRecordID = currentRecordID
        let remoteHost = Self.remoteAIDestination(for: settings)
        if let remoteHost, cloudConsent?.recordID != analysisRecordID || cloudConsent?.host != remoteHost {
            cloudConsentRequest = CloudConsentRequest(host: remoteHost, recallingReviewedPages: recallingReviewedPages)
            return
        }
        let sendsPagesAway = remoteHost != nil && cloudConsent?.allowed == true
        attestation.noSecurityElementsConfirmed = false
        isAnalyzing = true
        analysisUsedLearning = nil
        analysisProgressText = "Analyzujem stránky…"
        let doc = UncheckedSendable(document)
        let baseAnalysis = await Task.detached(priority: .userInitiated) {
            let engine = PDFAnalysisEngine()
            return engine.analyze(document: doc.value)
        }.value ?? .empty()
        guard analysisRecordID == currentRecordID, !Task.isCancelled else { return }
        // The page counts are known before detection: show them while it runs
        // instead of "0 strán · 0 neprázdne · 0 listov" (2026-12-10).
        analysis.totalPages = baseAnalysis.totalPages
        analysis.nonEmptyPages = baseAnalysis.nonEmptyPages
        analysis.estimatedSheetsDuplex = baseAnalysis.estimatedSheetsDuplex

        analysisProgressText = "Detegujem bezpečnostné prvky…"
        let selectedSettings = settings
        let readiness = Self.aiVisionReadiness(for: selectedSettings)
        analysisWarning = {
            if case .unavailable = readiness {
                return readiness.message
            }
            return nil
        }()
        var pipeline = detectionPipelineFactory(selectedSettings, exampleBank)
        var usesLearning: Bool?
        if var layered = pipeline.builtin as? LayeredDetectionProvider {
            let learned = await regionModels.active()
            usesLearning = learned != nil
            layered = layered.withLearnedSource(await loadActiveLearnedSource())
                .withRegionModel(learned)
            detectorIdentifier = layered.identifier
            // `buildPipeline` is static and cannot capture the store, so the
            // per-page progress hook is attached here on a copy.
            var reporting = layered
            reporting.progress = { [weak self] processed, total in
                Task { @MainActor in
                    self?.analysisProgressText =
                        "Detegujem bezpečnostné prvky… strana \(processed) z \(total)"
                }
            }
            pipeline = DetectionPipeline(builtin: reporting, llmProvider: pipeline.llmProvider)
        }
        if remoteHost != nil, !sendsPagesAway {
            pipeline = DetectionPipeline(builtin: pipeline.builtin, llmProvider: nil)
        }
        let recall = recallingReviewedPages && selectedSettings.learnFromReviews
        let digest = recall ? trainingDocumentDigest : nil
        let detected: [SecurityElement]
        if let digest, selectedSettings.aiMode == .builtInOnDevice,
           pipeline.builtin is LayeredDetectionProvider, pipeline.llmProvider == nil,
           let saved = await completeReview(for: digest, analysis: baseAnalysis) {
            detected = saved
        } else {
            guard analysisRecordID == currentRecordID, !Task.isCancelled else { return }
            let outcome = await Task.detached(priority: .userInitiated) { [doc, pipeline] in
                await pipeline.detectWithStatus(in: doc.value, pageAnalyses: baseAnalysis.pageAnalyses)
            }.value
            guard analysisRecordID == currentRecordID, !Task.isCancelled else { return }
            analysisUsedLearning = usesLearning
            if let failureMessage = outcome.failureMessage {
                analysisWarning = "\(failureMessage) Vstavaná detekcia zostáva aktívna."
            }
            if let bankLoadError = await exampleBank.loadError, !bankWarningShown {
                showBankWarningOnce(bankLoadError)
            }
            // A review can change while detection runs. Always read it again here.
            if let digest, let pages = try? await exampleBank.reviewedPages() {
                detected = ReviewedPageRecall.apply(to: outcome.elements, documentSHA256: digest, reviewedPages: pages)
            } else {
                detected = outcome.elements
            }
        }
        guard analysisRecordID == currentRecordID, !Task.isCancelled else { return }

        let merged = Self.keepingDecisions(of: securityElements, in: enrich(detected))

        blankPagesWithConfirmedElements = []
        analysis = DocumentAnalysis(
            totalPages: baseAnalysis.totalPages,
            nonEmptyPages: baseAnalysis.nonEmptyPages,
            estimatedSheetsDuplex: baseAnalysis.estimatedSheetsDuplex,
            pageAnalyses: baseAnalysis.pageAnalyses,
            securityElements: merged,
            suggestedTitle: baseAnalysis.suggestedTitle,
            analyzedAt: Date())
        // A new analysis replaces the suggestions; it is not a reviewer's edit, so
        // it must neither erase review decisions from the bank nor invalidate
        // stored page reviews (see `securityElementsChanged`).
        resettingSecurityReview = true
        securityElements = merged
        resettingSecurityReview = false
        reconcileBlankPagesWithConfirmedElements()
        reviewedNonEmptyPages = []
        reviewUpdatedAt = nil
        sheetMethod = .duplexEstimate
        prepareAttestationPrefill()
        await suggestDocumentKindFromScan(document: UncheckedSendable(document), recordID: analysisRecordID)
        // The OCR above suspends: a newer document may have run meanwhile, so
        // never touch shared state (not even .unavailable) when stale.
        guard analysisRecordID == currentRecordID, !Task.isCancelled else { return }
        inputSignatureInspection = .unavailable(
            detail: "Kontrola vstupných elektronických podpisov prebieha.")
        if let sourceURL {
            let inspection = await InputSignatureVerificationService(
                provider: signingProvider).inspect(inputURL: sourceURL)
            guard SessionResultGuard.accepts(
                resultFor: analysisRecordID,
                currentRecordID: currentRecordID,
                taskIsCancelled: Task.isCancelled) else { return }
            inputSignatureInspection = inspection
            recomputePreflight()
        }
        isAnalyzing = false
        analysisProgressText = ""
        learnFromReviewedPages()
    }

    /// The local detector visits only nonempty pages. Skip it only when recall
    /// would replace every result. An empty set of boxes is a valid page review.
    private func completeReview(for digest: String, analysis: DocumentAnalysis) async -> [SecurityElement]? {
        guard analysis.nonEmptyPages > 0 else { return nil }
        // Opening the same PDF again can race a queued edit from the previous session.
        await waitForBankWrites()
        let writes = bankWork
        guard let pages = try? await exampleBank.reviewedPages(), writes == bankWork else { return nil }
        let matching = pages.filter { $0.documentSHA256 == digest }
        guard matching.count == analysis.nonEmptyPages else { return nil }
        var needed = Set(analysis.pageAnalyses.lazy.filter { !$0.isEmpty }.map(\.pageIndex))
        for page in matching {
            guard needed.remove(page.pageIndex) != nil else { return nil }
            for item in page.boxes {
                let box = item.box
                guard item.kind.visualKind == item.kind,
                      box.x >= 0, box.y >= 0, box.width > 0, box.height > 0,
                      box.x + box.width <= 1, box.y + box.height <= 1 else { return nil }
            }
        }
        guard needed.isEmpty else { return nil }
        return ReviewedPageRecall.apply(to: [], documentSHA256: digest, reviewedPages: matching)
    }

    /// A new analysis replaces only the suggestions nobody decided about. What the person
    /// added, confirmed or rejected stays, and the same place is not suggested again.
    static func keepingDecisions(of current: [SecurityElement], in detected: [SecurityElement]) -> [SecurityElement] {
        let decided = current.filter { !$0.detectedByAI || $0.reviewState != .pending }
        let open = detected.filter { new in
            !decided.contains { old in
                guard old.id != new.id else { return true }
                guard old.observation != .physicalOriginal, old.pageIndex == new.pageIndex else { return false }
                let overlap = SecurityElementMerger.iou(old.boundingBox, new.boundingBox)
                return overlap > 0.6 || (old.kind == new.kind && overlap > 0.4)
            }
        }
        return open + decided
    }

    private func enrich(_ elements: [SecurityElement]) -> [SecurityElement] {
        elements.map { element in
            var copy = element
            if copy.verbalDescription.isEmpty && !copy.kind.requiresHumanDescription {
                copy.verbalDescription = copy.locationDescription(pageSizePt: .zero) + "."
            }
            return copy
        }
    }

    func prepareAttestationPrefill() {
        let profile = activeProfile()
        var data = attestation
        data.performingPerson = profile
        data.originalDocumentOrder = 1
        data.originalDocumentName = ConversionOutputNaming.readableName(sourceNameOverride
            ?? sourceURL?.deletingPathExtension().lastPathComponent
            ?? analysis.suggestedTitle ?? "")
        data.newDocumentName = (data.originalDocumentName.isEmpty ? "dokument" : data.originalDocumentName) + ".pdf"
        updateSheetCounts(in: &data)
        data.originalDocumentTypeLabel = "Iný dokument"
        suggestedDocumentKind = document.flatMap(DocumentKindClassifier.suggestKind(in:))
        data.newDocumentFormatLabel = "PDF/A-2"
        data.usedDeviceDescription = "Skenovanie / import do aplikácie Chevron7"
        attestation = data
    }

    /// Scan fallback for the kind suggestion: embedded text already ran in the
    /// prefill, so this OCRs only when it stayed silent. Stale runs (a newer
    /// document meanwhile) drop their result.
    func suggestDocumentKindFromScan(document: UncheckedSendable<PDFDocument>, recordID: UUID) async {
        guard suggestedDocumentKind == nil else { return }
        guard let text = await DocumentKindClassifier.recognizedFirstPageText(in: document.value) else { return }
        guard recordID == currentRecordID, !Task.isCancelled, self.document === document.value else { return }
        if suggestedDocumentKind == nil {
            suggestedDocumentKind = DocumentKindClassifier.suggestKind(firstPageText: text)
        }
    }

    private func updateSheetCounts(in data: inout AttestationData) {
        // Blank scans do not add sheets. Different sizes cannot share the same duplex sheet.
        let counts = analysis.pageAnalyses.reduce(into: [PaperClassification: Int]()) { counts, page in
            if !page.isEmpty { counts[page.sizeClass, default: 0] += 1 }
        }
        let previous = data.paperSizeBreakdown
        data.paperSizeBreakdown = counts.keys.sorted { $0.rawValue < $1.rawValue }.map { size in
            let pages = counts[size, default: 0]
            let sheets = switch sheetMethod {
            case .oneSheetPerPage: pages
            case .duplexEstimate: (pages + 1) / 2
            case .manual: previous.first { $0.sizeClass == size }?.sheets ?? (pages + 1) / 2
            }
            return .init(sizeClass: size, sheets: sheets)
        }
        data.numberOfSheets = data.paperSizeBreakdown.reduce(0) { $0 + $1.sheets }
        data.sheetCountingMethod = sheetMethod
        data.nonEmptyPageCount = analysis.nonEmptyPages
    }

    func applySheetMethodChange() {
        var data = attestation
        updateSheetCounts(in: &data)
        attestation = data
    }

    func setManualSheetCount(_ count: Int, for size: PaperClassification) {
        guard sheetMethod == .manual, (1...999).contains(count),
              let index = attestation.paperSizeBreakdown.firstIndex(where: { $0.sizeClass == size }) else { return }
        var data = attestation
        data.paperSizeBreakdown[index].sheets = count
        data.numberOfSheets = data.paperSizeBreakdown.reduce(0) { $0 + $1.sheets }
        attestation = data
    }

    func addSecurityElement(kind: SecurityElement.Kind, pageIndex: Int, rect: NormalizedRect) {
        let element = SecurityElement(
            kind: kind,
            pageIndex: pageIndex,
            boundingBox: rect,
            confidence: 1.0,
            verbalDescription: "",
            detectedByAI: false,
            reviewState: .pending)
        securityElements.append(enrich([element]).first!)
        touchReview()
        unmarkPageReviewed(pageIndex)
        selectedElementID = element.id
    }

    func confirmSecurityElement(id: UUID) {
        updateReviewState(id: id, state: .confirmed)
    }

    /// A rejected finding no longer reacts on the canvas, so it also leaves the selection.
    func rejectSecurityElement(id: UUID) {
        updateReviewState(id: id, state: .rejected)
        if selectedElementID == id { selectedElementID = nil }
    }

    func returnSecurityElementToReview(id: UUID) {
        updateReviewState(id: id, state: .pending)
    }

    func markPageReviewed(_ pageIndex: Int) {
        guard analysis.pageAnalyses.contains(where: { $0.pageIndex == pageIndex && !$0.isEmpty }) else {
            return
        }
        guard !securityElements.contains(where: { $0.pageIndex == pageIndex && $0.reviewState == .pending }) else { return }
        reviewedNonEmptyPages.insert(pageIndex)
        recordReviewedTrainingPage(pageIndex)
        touchReview()
        recomputePreflight()
    }

    /// Marks the page reviewed and moves the preview to the next page that still
    /// needs a look, so a long document is one click per page.
    func markPageReviewedAndAdvance(_ pageIndex: Int) {
        markPageReviewed(pageIndex)
        let remaining = unconfirmedNonEmptyPages
        if let next = remaining.first(where: { $0 > pageIndex }) ?? remaining.first {
            previewPageIndex = next
        }
    }

    /// Confirms every pending finding on one page after the advocate checked
    /// them on the canvas.
    func confirmAllPendingElements(onPage pageIndex: Int) {
        for element in securityElements where element.pageIndex == pageIndex && element.reviewState == .pending {
            confirmSecurityElement(id: element.id)
        }
    }

    func pendingElementCount(onPage pageIndex: Int?) -> Int {
        securityElements.filter { $0.reviewState == .pending && (pageIndex == nil || $0.pageIndex == pageIndex) }.count
    }

    /// Rejects every finding still waiting for review, on one page or (nil) in the whole
    /// document, when the detector proposed nonsense. Each rejection teaches the learning
    /// bank like a single one, and a rejected finding can be returned to review from its row.
    @discardableResult
    func rejectAllPendingElements(onPage pageIndex: Int? = nil) -> Int {
        var updated = securityElements
        let pending = updated.indices.filter {
            updated[$0].reviewState == .pending && (pageIndex == nil || updated[$0].pageIndex == pageIndex)
        }
        guard !pending.isEmpty else { return 0 }
        for index in pending { updated[index].reviewState = .rejected }

        // We know every edit here. Publish once and apply the same page and crop invalidations
        // directly, without rediscovering the changes by diffing the whole document for each row.
        resettingSecurityReview = true
        securityElements = updated
        resettingSecurityReview = false
        reconcileBlankPagesWithConfirmedElements()

        let hash = documentData.map { AttestationClauseGenerator.sha256Hex(of: $0) }
        let bank = exampleBank
        func invalidate(_ page: Int) {
            reviewedNonEmptyPages.remove(page)
            if let hash {
                enqueueBankWork { try await bank.invalidateReviewedPage(documentSHA256: hash, pageIndex: page) }
            }
        }
        // Keep each bank operation independently recoverable and in the original decision order.
        for index in pending {
            let element = updated[index]
            invalidate(element.pageIndex)
            if element.observation == .physicalOriginal, let output = element.newDocumentPageIndex,
               output != element.pageIndex {
                invalidate(output)
            }
            enqueueBankWork { try await bank.remove(id: element.id) }
            recordReviewDecision(element, state: .rejected)
            if selectedElementID == element.id { selectedElementID = nil }
        }
        touchReview()
        recomputePreflight()
        return pending.count
    }

    func unmarkPageReviewed(_ pageIndex: Int) {
        reviewedNonEmptyPages.remove(pageIndex)
        invalidateTrainingPage(pageIndex)
        touchReview()
        recomputePreflight()
    }

    private func updateReviewState(id: UUID, state: SecurityElementReviewState) {
        guard let index = securityElements.firstIndex(where: { $0.id == id }) else { return }
        securityElements[index].reviewState = state
        touchReview()
        recomputePreflight()
        recordReviewDecision(securityElements[index], state: state)
    }

    /// Index of an element whose content may change. A rejected element is locked: any
    /// edit would drop its negative example from the bank (`securityElementsChanged`),
    /// so only "Vrátiť na kontrolu" may touch it.
    private func editableIndex(of id: UUID) -> Int? {
        guard let index = securityElements.firstIndex(where: { $0.id == id }),
              !securityElements[index].isLockedByRejection else { return nil }
        return index
    }

    private func enqueueBankWork(edit: CropEdit? = nil, _ operation: @escaping @Sendable () async throws -> Void) {
        queuedCrop = nil
        let previous = bankWork
        bankWork = Task { [weak self] in
            await previous?.value
            if let edit {
                guard !edit.superseded else { return }
                if self?.queuedCrop?.edit === edit { self?.queuedCrop = nil }
            }
            do { try await operation() }
            catch { self?.showBankWarningOnce(error) }
        }
    }

    // A drag invalidates the same training page repeatedly. Reuse its document key
    // until the underlying bytes change, and capture that key before queuing work.
    private var trainingDocumentDigest: String? {
        if let cachedTrainingDigest { return cachedTrainingDigest }
        guard let documentData else { return nil }
        let digest = AttestationClauseGenerator.sha256Hex(of: documentData)
        cachedTrainingDigest = digest
        return digest
    }

    private func invalidateTrainingPage(_ pageIndex: Int) {
        guard let hash = trainingDocumentDigest else { return }
        let bank = exampleBank
        enqueueBankWork { try await bank.invalidateReviewedPage(documentSHA256: hash, pageIndex: pageIndex) }
    }

    private func securityElementsChanged(from old: [SecurityElement]) {
        guard !resettingSecurityReview else { return }
        // Filtering by page preserves an equal prefix and suffix. Compare only the middle,
        // usually the single finding being dragged, even when a page occurs on both sides.
        let updated = securityElements
        var start = 0, oldEnd = old.count, newEnd = updated.count
        while start < oldEnd, start < newEnd, old[start] == updated[start] { start += 1 }
        while start < oldEnd, start < newEnd, old[oldEnd - 1] == updated[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        let before = old[start..<oldEnd], after = updated[start..<newEnd]
        guard !before.isEmpty || !after.isEmpty else { return }
        attestation.noSecurityElementsConfirmed = false
        reconcileBlankPagesWithConfirmedElements()
        let pages = Set((before + after).flatMap { [$0.pageIndex] + ($0.newDocumentPageIndex.map { [$0] } ?? []) })
        func affects(_ element: SecurityElement, page: Int) -> Bool {
            element.pageIndex == page || (element.observation == .physicalOriginal && element.newDocumentPageIndex == page)
        }
        for page in pages where before.filter({ affects($0, page: page) }) != after.filter({ affects($0, page: page) }) {
            reviewedNonEmptyPages.remove(page)
            invalidateTrainingPage(page)
        }
        // Changed or deleted crops must not continue teaching their previous label or geometry.
        // Keep the full membership check because an identical crop may survive outside the middle.
        let changed = before.filter { prior in !updated.contains(prior) }
        let bank = exampleBank
        if !changed.isEmpty {
            enqueueBankWork { for element in changed { try await bank.remove(id: element.id) } }
        }
        // An edit that keeps a finding confirmed (numeric box, snap or refine)
        // must still teach the detector: record it again with its new content. Review-state
        // changes record themselves in `updateReviewState`.
        for prior in changed where prior.reviewState == .confirmed {
            if let current = updated.first(where: { $0.id == prior.id }), current.reviewState == .confirmed {
                recordReviewDecision(current, state: .confirmed)
            }
        }
    }

    /// A confirmed finding is content even when the low-ink scan was classified blank.
    /// Restore the automatic result when that finding is removed or returned to review.
    private func reconcileBlankPagesWithConfirmedElements() {
        let confirmedPages = Set(confirmedSecurityElements.map(\.pageIndex))
        for index in analysis.pageAnalyses.indices {
            let page = analysis.pageAnalyses[index].pageIndex
            if blankPagesWithConfirmedElements.remove(page) != nil { analysis.pageAnalyses[index].isEmpty = true }
            if analysis.pageAnalyses[index].isEmpty && confirmedPages.contains(page) {
                blankPagesWithConfirmedElements.insert(page)
                analysis.pageAnalyses[index].isEmpty = false
            }
        }
        let count = analysis.pageAnalyses.filter { !$0.isEmpty }.count
        if count != analysis.nonEmptyPages {
            analysis.nonEmptyPages = count
            analysis.estimatedSheetsDuplex = max((count + 1) / 2, analysis.totalPages == 0 ? 0 : 1)
            attestation.nonEmptyPageCount = count
            applySheetMethodChange()
        }
    }

    private func recordReviewDecision(_ element: SecurityElement, state: SecurityElementReviewState) {
        guard settings.learnFromReviews, let document, let documentData else { return }
        let recorder = bankRecorderFactory(exampleBank, detectorIdentifier)
        let doc = UncheckedSendable(document)
        let edit = adjustingBox && state == .confirmed && element.trainingKind != nil ? CropEdit() : nil
        enqueueBankWork(edit: edit) {
            switch state {
            case .confirmed:
                try await recorder.record(document: doc.value, documentData: documentData,
                                          element: element, label: .kind(element.kind))
            case .rejected:
                try await recorder.record(document: doc.value, documentData: documentData,
                                          element: element, label: .negative)
            case .pending:
                try await recorder.forget(elementID: element.id)
            }
        }
        if let edit { queuedCrop = (element.id, currentRecordID, document, documentData, edit) }
    }

    private func recordReviewedTrainingPage(_ pageIndex: Int) {
        guard settings.learnFromReviews, let document, let documentData else { return }
        let recorder = bankRecorderFactory(exampleBank, detectorIdentifier)
        let doc = UncheckedSendable(document)
        // An unboxed physical observation must not become an unlabelled object in a training image.
        guard !securityElements.contains(where: { $0.observation == .physicalOriginal && $0.reviewState != .rejected
            && ($0.pageIndex == pageIndex || $0.newDocumentPageIndex == pageIndex) }) else {
            invalidateTrainingPage(pageIndex)
            return
        }
        let elements = securityElements.filter { $0.pageIndex == pageIndex }
        enqueueBankWork {
            try await recorder.recordReviewedPage(document: doc.value, documentData: documentData,
                                                   pageIndex: pageIndex, elements: elements)
        }
    }

    var canConfirmNoSecurityElements: Bool {
        !isAnalyzing && analysis.nonEmptyPages > 0 && unreviewedNonEmptyPages.isEmpty
            && pendingSecurityElementCount == 0 && confirmedSecurityElements.isEmpty
    }

    func confirmNoSecurityElements() {
        guard canConfirmNoSecurityElements else { return }
        attestation.noSecurityElementsConfirmed = true
        reviewUpdatedAt = Date()
        recomputePreflight()
    }

    @discardableResult
    func addPhysicalSecurityElement(kind: SecurityElement.Kind, pageIndex: Int,
                                    description: String, location: String,
                                    newDocumentPageIndex: Int?) -> UUID {
        let element = SecurityElement(kind: kind, pageIndex: pageIndex, boundingBox: .zero,
            confidence: 1, verbalDescription: description, detectedByAI: false, reviewState: .pending,
            observation: .physicalOriginal, originalLocation: location, newDocumentPageIndex: newDocumentPageIndex)
        securityElements.append(element)
        selectedElementID = element.id
        touchReview()
        recomputePreflight()
        return element.id
    }

    func updatePhysicalElement(id: UUID, location: String, newDocumentPageIndex: Int?) {
        guard let index = editableIndex(of: id) else { return }
        securityElements[index].originalLocation = location
        securityElements[index].newDocumentPageIndex = newDocumentPageIndex
        invalidateReview(for: index)
    }

    private func showBankWarningOnce(_ error: Error) {
        guard !bankWarningShown else { return }
        bankWarningShown = true
        analysisWarning = "Lokálny dataset sa nepodarilo aktualizovať (\(error.localizedDescription)). Kontrola pokračuje."
    }

    /// Synchronizes dataset export and deletion with pending review writes.
    func waitForBankWrites() async {
        while let work = bankWork {
            queuedCrop = nil
            await work.value
            if bankWork == work { return }
        }
    }

    private func invalidateReview(for index: Int) {
        guard securityElements.indices.contains(index) else { return }
        securityElements[index].reviewState = .pending
        touchReview()
        recomputePreflight()
    }

    private func touchReview() {
        attestation.noSecurityElementsConfirmed = false
        reviewUpdatedAt = Date()
    }

    @discardableResult
    func duplicateElement(id: UUID) -> UUID? {
        guard let index = editableIndex(of: id) else { return nil }
        var copy = securityElements[index]
        copy.id = UUID()
        copy.detectedByAI = false
        copy.reviewState = .pending
        copy.boundingBox = ElementGeometry.moved(copy.boundingBox, center:
            NormalizedPoint(x: copy.boundingBox.midX + 0.04,
                            y: copy.boundingBox.midY + 0.06))
        securityElements.insert(copy, at: index + 1)
        unmarkPageReviewed(copy.pageIndex)
        selectedElementID = copy.id
        return copy.id
    }

    func removeSecurityElement(id: UUID) {
        guard editableIndex(of: id) != nil else { return }
        if lastDeletedElement == nil, let removed = securityElements.first(where: { $0.id == id }) {
            lastDeletedElement = (removed, securityElements.firstIndex(where: { $0.id == id }) ?? 0)
        }
        securityElements.removeAll { $0.id == id }
        touchReview()
        recomputePreflight()
    }

    enum DeleteOutcome: Equatable { case removed, rejected, ignored }

    /// The delete action of the Nálezy row and the Delete key. A pending AI suggestion is
    /// rejected instead, so the detector learns from the mistake; a rejected finding stays
    /// as the negative example it is; anything else (hand-drawn, or an AI finding the
    /// advocate already confirmed) is removed and can be restored with undo.
    @discardableResult
    func deleteOrRejectSecurityElement(id: UUID) -> DeleteOutcome {
        guard let element = securityElements.first(where: { $0.id == id }) else { return .ignored }
        switch element.deleteAction {
        case .none:
            return .ignored
        case .reject:
            rejectSecurityElement(id: id)
            return .rejected
        case .remove:
            removeSecurityElement(id: id)
            return .removed
        }
    }

    /// Scan boxes of one page that react to clicks and drags on the canvas. Rejected
    /// findings are drawn beneath the rest but never hit-tested, resized or snapped.
    func interactiveCanvasElements(onPage pageIndex: Int) -> [SecurityElement] {
        securityElements.filter { $0.pageIndex == pageIndex && $0.hasScanRegion && !$0.isLockedByRejection }
    }

    func undoDelete() {
        guard let (element, index) = lastDeletedElement else { return }
        var restored = element
        if !securityElements.contains(where: { $0.id == restored.id }) {
            let insertAt = min(index, securityElements.count)
            securityElements.insert(restored, at: insertAt)
            touchReview()
            unmarkPageReviewed(restored.pageIndex)
        }
        lastDeletedElement = nil
        recomputePreflight()
    }

    private func ensureSnapAssets() async -> Bool {
        if snapAssetsReady { return true }
        snapAssetProgress = 0
        defer { snapAssetProgress = nil }
        do {
            try await snapper.ensureAssets { fraction in
                Task { @MainActor in self.snapAssetProgress = fraction }
            }
            snapAssetsReady = true
            snapUnavailableReason = nil
            return true
        } catch {
            snapUnavailableReason = "Presný výber prvku nie je dostupný (model sa nepodarilo stiahnuť). Rámec nakreslite ručne."
            return false
        }
    }

    private func renderedPage(_ pageIndex: Int) -> CGImage? {
        guard let document, let page = document.page(at: pageIndex) else { return nil }
        return BuiltInVisionProvider.render(page: page, targetWidth: 1200)?.cgImage
    }

    /// Click without drag on a freshly placed element: segment at the point and
    /// tighten that element's box in place. On failure the placeholder stays so
    /// the advocate can adjust it by hand.
    @discardableResult
    func snapPlacedElement(id: UUID, at point: NormalizedPoint) async -> Bool {
        guard let element = editableIndex(of: id).map({ securityElements[$0] }), element.hasScanRegion,
              await ensureSnapAssets(), let image = renderedPage(element.pageIndex) else { return false }
        let box = UncheckedSendableImage(image)
        guard let rect = try? await snapper.snap(pageImage: box.image, seed: point) else { return false }
        updateElementBoundingBox(id: id, boundingBox: rect)
        return true
    }

    func refineElement(id: UUID) async {
        guard let element = editableIndex(of: id).map({ securityElements[$0] }), element.hasScanRegion,
              await ensureSnapAssets(), let image = renderedPage(element.pageIndex) else { return }
        let box = UncheckedSendableImage(image)
        guard let rect = try? await snapper.refine(pageImage: box.image, box: element.boundingBox) else { return }
        updateElementBoundingBox(id: id, boundingBox: rect)
    }

    func placeElement(kind: SecurityElement.Kind, at center: NormalizedPoint, pageIndex: Int? = nil) -> UUID {
        let targetPage = pageIndex ?? previewPageIndex
        let element = SecurityElement(
            kind: kind,
            pageIndex: targetPage,
            boundingBox: ElementGeometry.clampedCentered(center: center),
            confidence: 1.0,
            verbalDescription: "",
            detectedByAI: false,
            reviewState: .pending)
        securityElements.append(enrich([element]).first!)
        touchReview()
        unmarkPageReviewed(targetPage)
        selectedElementID = element.id
        return element.id
    }

    func drawElement(id: UUID, from anchor: NormalizedPoint, to corner: NormalizedPoint) {
        guard let index = editableIndex(of: id) else { return }
        securityElements[index].boundingBox = ElementGeometry.resized(from: anchor, to: corner)
        invalidateReview(for: index)
    }

    func moveElement(id: UUID, center: NormalizedPoint) {
        guard let index = editableIndex(of: id) else { return }
        let previous = securityElements[index]
        securityElements[index].boundingBox =
            ElementGeometry.moved(securityElements[index].boundingBox, center: center)
        if previous.verbalDescription == previous.locationDescription(pageSizePt: .zero) + "." {
            securityElements[index].verbalDescription = securityElements[index].locationDescription(pageSizePt: .zero) + "."
        }
        invalidateReview(for: index)
    }

    func elementID(at point: NormalizedPoint, pageIndex: Int) -> UUID? {
        ElementGeometry.hitTest(
            elements: interactiveCanvasElements(onPage: pageIndex).map { ($0.id, $0.pageIndex, $0.boundingBox) },
            point: point,
            pageIndex: pageIndex)
    }

    func isResizeHandle(_ id: UUID, at point: NormalizedPoint) -> Bool {
        guard let index = editableIndex(of: id) else { return false }
        let element = securityElements[index]
        return ElementGeometry.isInResizeHandle(element.boundingBox, point)
    }

    func updateElementPage(id: UUID, pageIndex: Int) {
        if let index = editableIndex(of: id) {
            let previous = securityElements[index]
            securityElements[index].pageIndex = pageIndex
            if previous.verbalDescription == previous.locationDescription(pageSizePt: .zero) + "." {
                securityElements[index].verbalDescription = securityElements[index].locationDescription(pageSizePt: .zero) + "."
            }
            invalidateReview(for: index)
        }
    }

    func updateElementKind(id: UUID, kind: SecurityElement.Kind) {
        if let index = editableIndex(of: id) {
            let previous = securityElements[index]
            if previous.verbalDescription == previous.locationDescription(pageSizePt: .zero) + "." { securityElements[index].verbalDescription = "" }
            securityElements[index].kind = kind
            invalidateReview(for: index)
        }
    }

    func updateElementDescription(id: UUID, text: String) {
        if let index = editableIndex(of: id) {
            securityElements[index].verbalDescription = text
            invalidateReview(for: index)
        }
    }

    func updateElementBoundingBox(id: UUID, boundingBox: NormalizedRect) {
        guard let index = editableIndex(of: id) else { return }
        let clamped = NormalizedRect(
            x: min(max(boundingBox.x, 0), 1),
            y: min(max(boundingBox.y, 0), 1),
            width: min(max(boundingBox.width, 0.01), 1),
            height: min(max(boundingBox.height, 0.01), 1))
        let prior = queuedCrop
        adjustingBox = true
        defer { adjustingBox = false }
        securityElements[index].boundingBox = NormalizedRect(
            x: min(clamped.x, 1 - clamped.width),
            y: min(clamped.y, 1 - clamped.height),
            width: min(clamped.width, 1),
            height: min(clamped.height, 1))
        // Option-arrow repeats and numeric changes replace only an earlier
        // correction of the same confirmed crop, never its initial decision.
        if let prior, let next = queuedCrop, prior.edit !== next.edit,
           prior.id == id, next.id == id, prior.record == next.record,
           prior.document === next.document, prior.data == next.data {
            prior.edit.superseded = true
        }
    }

    func refreshIdentities() async {
        guard !externalSigningIsBusy() else { return }
        guard !isRefreshingIdentities else { return }
        isRefreshingIdentities = true
        defer { isRefreshingIdentities = false }

        // The slots first: they answer at once, so an empty answer from the drivers is never
        // shown as an empty reader while CryptoTokenKit sees a card.
        readerSlotsReportCard = await readerSlotsHaveCard()
        applyReaderIdentities(await signingProvider.availableIdentities())
        if !identities.isEmpty, !signingPIN.isEmpty, !hasResolvedCertificate {
            await resolveCertificateForAuthorization()
        }
    }

    /// Takes what the reader reports, from `refreshIdentities` or the shared
    /// `CardReaderStatus` poll, so the clause step knows the card too.
    func refreshMandateCardState() {
        mandateCardState = readMandateCardState()
    }

    func applyReaderIdentities(_ discovered: [SigningIdentityInfo]) {
        refreshMandateCardState()
        readerAnswered = true
        // The drivers list no card: ask the slots whether one is there all the same (a card
        // without its driver), so the step never asks for a card that is already in.
        if discovered.isEmpty {
            Task { await refreshReaderSlotPresence() }
        }
        // Whether a card is in the reader and what CryptoTokenKit sees on it, not the identity
        // list: resolving the PIN rewrites that list without any card changing.
        let card = ZakoReaderCard(hasCard: !discovered.isEmpty, mandate: mandateCardState)
        let cardChanged = lastReaderCard.map { $0 != card } ?? false
        lastReaderCard = card
        guard !isAuthorizing, !isResolvingCertificate else { return }
        // An error about the previous card no longer applies once it was taken out or swapped.
        // Only on the authorize step and outside a card flow: the done step's error is about
        // EZZK, and a running flow reports on the card it reads.
        if cardChanged, step == .authorize, pendingCardAction == nil, lastError != nil {
            lastError = nil
        }
        if identities != discovered { identities = discovered }
        if identities.isEmpty {
            if !signingPIN.isEmpty { signingPIN = "" }
            certificateLoadError = nil
            lastCertificateLoadPIN = nil
            selectedIdentityID = nil
            return
        }
        if selectedIdentityID == nil || !identities.contains(where: { $0.id == selectedIdentityID }) {
            selectedIdentityID = identities.first(where: { $0.isMandateCertificate })?.id
                ?? identities.first?.id
        }
    }

    func refreshReaderSlotPresence() async {
        readerSlotsReportCard = await readerSlotsHaveCard()
    }

    /// Whether the card line and the checklist may speak about the card yet (`cardReading`).
    var cardReading: ZakoCardReading {
        Self.cardReading(isDemo: signingProviderIsDemo, readerAnswered: readerAnswered,
                         resolvingCertificate: isResolvingCertificate || cardPrompt == .checkingCard,
                         hasIdentities: !identities.isEmpty, mandateKnown: mandateCardState != .noCard,
                         slotsReportCard: readerSlotsReportCard)
    }

    /// A card that is known (identities, or CryptoTokenKit's mandate state) is settled. Without
    /// one: before the drivers first answer, or while the card is being read, the state is not
    /// known yet; a card the slots report but no driver lists is a card that cannot be read,
    /// never an empty reader.
    nonisolated static func cardReading(isDemo: Bool, readerAnswered: Bool, resolvingCertificate: Bool,
                                        hasIdentities: Bool, mandateKnown: Bool,
                                        slotsReportCard: Bool?) -> ZakoCardReading {
        if isDemo || hasIdentities || mandateKnown { return .settled }
        if !readerAnswered || resolvingCertificate { return .checking }
        if slotsReportCard == true { return .unreadCard }
        return .settled
    }

    var hasResolvedCertificate: Bool {
        signingProviderIsDemo || identities.contains {
            $0.id.hasPrefix(EngineBridgeSigningProvider.certificateIdentityPrefix)
        }
    }

    func resolveCertificateForAuthorization(force: Bool = false) async {
        guard !externalSigningIsBusy() else { return }
        guard !signingProviderIsDemo, !signingPIN.isEmpty || !cardNeedsTypedPIN,
              !isResolvingCertificate else { return }
        guard force || !hasResolvedCertificate else { return }
        guard force || lastCertificateLoadPIN != signingPIN else { return }

        let pin = signingPIN
        isResolvingCertificate = true
        lastCertificateLoadPIN = pin
        let resolved = await middlewareInput.during(asksEIDForBOK) {
            await signingProvider.resolveIdentities(pin: pin)
        }
        isResolvingCertificate = false

        guard !Task.isCancelled else { return }
        guard pin == signingPIN else {
            lastCertificateLoadPIN = nil
            guard !signingPIN.isEmpty else { return }
            await resolveCertificateForAuthorization(force: true)
            return
        }

        if let resolved, !resolved.isEmpty {
            identities = resolved
            selectedIdentityID = resolved.first(where: { $0.isMandateCertificate })?.id
                ?? resolved.first?.id
            certificateLoadError = nil
        } else {
            certificateLoadError = (signingProvider as? EngineBridgeSigningProvider)?.lastResolveError
                ?? "Načítanie certifikátov z karty zlyhalo."
        }
    }

    /// An eID asks for its BOK in the eID client's own window; other cards take the PIN here.
    var cardNeedsTypedPIN: Bool {
        !(identities.first?.usesProtectedAuthenticationPath ?? false)
    }

    /// Synthetic identita = typ certifikátu ešte nie je overený (čaká na PIN).
    var isCertificateTypePending: Bool {
        selectedIdentity?.id.hasPrefix("engine:") == true
    }

    var selectedIdentity: SigningIdentityInfo? {
        identities.first(where: { $0.id == selectedIdentityID })
    }

    /// Whether the engine asks the eID client for the BOK, in its own window, for the card's identity.
    var asksEIDForBOK: Bool {
        EIDKeyboardHandoff.applies(to: selectedIdentity ?? identities.first)
    }

    var mandateRequirementSatisfied: Bool {
        guard let identity = selectedIdentity else { return false }
        return identity.isMandateCertificate && identity.isQualified && identity.hasPrivateKey
    }

    /// Only the Demo signing provider, whose identities are never mandate certificates,
    /// may go on without one. A real card signs a conversion with its MQC or not at all.
    var requiresMandateOverride: Bool {
        signingProviderIsDemo && !hasValidMandateOverride
    }

    var hasValidMandateOverride: Bool {
        signingProviderIsDemo && allowNonMandateOverride && mandateOverrideIdentityID == selectedIdentityID
    }

    func setMandateOverride(_ enabled: Bool) {
        allowNonMandateOverride = enabled
        mandateOverrideIdentityID = enabled ? selectedIdentityID : nil
        recomputePreflight()
    }

    var signingProviderIsDemo: Bool {
        signingProvider is DemoSigningProvider
    }

    func recomputePreflight() {
        // The P→E checks (sheets, security elements, the scan's input signatures) do not apply to
        // an electronic original, whose own gate is `E2EVerificationGate` and `e2eReadyToAuthorize`.
        guard direction == .paperToElectronic else {
            preflightErrors = []
            validationErrors = []
            return
        }
        let result = AttestationPreflight.evaluate(
            attestation,
            securityElements: securityElements,
            hasSelectedIdentity: selectedIdentityID != nil,
            mandateRequirementSatisfied: mandateRequirementSatisfied
                || hasValidMandateOverride
                || isCertificateTypePending,
            inputSignatureInspection: inputSignatureInspection,
            unreviewedNonEmptyPages: unreviewedNonEmptyPages, documentPageCount: analysis.totalPages)
        // The evidence number is not the person's to fetch: authorization allocates it.
        let errors = result.errors.filter { $0 != .missingEvidenceNumber }
        preflightErrors = errors
        validationErrors = errors
    }

    func preparePreflight() {
        evidenceNumberError = nil
        recomputePreflight()
    }

    func fetchEvidenceNumber() async {
        guard !fetchingEvidenceNumber else { return }
        let requestID = currentRecordID
        evidenceRequestID = requestID
        evidenceNumberError = nil
        fetchingEvidenceNumber = true
        defer {
            if evidenceRequestID == requestID {
                fetchingEvidenceNumber = false
                evidenceRequestID = nil
            }
        }
        // The register is the legal record of every number already in use; if this build
        // could not read it, allocating or reusing a number could produce a duplicate the
        // app has no way to notice.
        if let loadError = evidenceStore.loadError {
            evidenceNumberError = loadError
            lastError = loadError
            recomputePreflight()
            return
        }
        // A number from one mode is never valid in another, so a reply that arrives after the
        // mode changed is dropped without an error.
        let mode = settingsStore.ezzkAccountController.mode
        // Outside Demo a real number must be backed by a real signature: the Demo signing
        // provider (no bundled engine or no card identity) would leave it without a record.
        if mode != .demo, signingProviderIsDemo {
            evidenceNumberError = EZZKError.demoSignatureOutsideDemo.errorDescription
            lastError = evidenceNumberError
            recomputePreflight()
            return
        }
        // A real number is allocated only for someone who can sign it with an MQC: an unused
        // one lapses at midnight. `requestEvidenceNumber` walks the card flow first.
        if mode != .demo, !signingProviderIsDemo { refreshMandateCardState() }
        if mode != .demo, let refusal = mandateGate.evidenceNumberRefusal {
            evidenceNumberError = refusal
            lastError = refusal
            recomputePreflight()
            return
        }
        // Demo numbers are a local simulation with no EZZK-side limit, so the pool (which
        // exists only to avoid asking the real EZZK again) plays no part there.
        if mode != .demo {
            let usedNumbers = EvidenceRecord.usedEvidenceNumbers(in: evidenceStore.records, mode: mode)
            if let entry = evidenceNumberPool.reusable(mode: mode, at: Date(), excluding: usedNumbers) {
                attestation.evidenceNumber = entry.number
                attestation.evidenceNumberAllocatedAt = entry.allocatedAt
                attestation.evidenceNumberMode = entry.mode
                evidenceNumberRequested = true
                lastError = nil
                evidenceNumberError = nil
                recomputePreflight()
                return
            }
        }
        do {
            let service = ezzkService
            var numbers = try await service.requestEvidenceNumbers(count: 1)
            if mode == .demo {
                // The Demo simulator counts from 1 again after every launch, so skip the
                // numbers the register already holds (bounded, in case it ever repeats).
                let usedNumbers = EvidenceRecord.usedEvidenceNumbers(in: evidenceStore.records, mode: mode)
                var attempts = 0
                while let candidate = numbers.first, usedNumbers.contains(candidate), attempts < 10_000 {
                    numbers = try await service.requestEvidenceNumbers(count: 1)
                    attempts += 1
                }
            }
            guard requestID == currentRecordID, !Task.isCancelled,
                  mode == settingsStore.ezzkAccountController.mode else { return }
            guard let number = numbers.first else {
                throw EZZKError.invalidResponse
            }
            // EZZK consumes an unused number at midnight of its allocation day.
            let allocatedAt = try await service.serverTime()
            guard requestID == currentRecordID, !Task.isCancelled,
                  mode == settingsStore.ezzkAccountController.mode else { return }
            attestation.evidenceNumber = number
            attestation.evidenceNumberAllocatedAt = allocatedAt
            attestation.evidenceNumberMode = mode
            if mode != .demo {
                evidenceNumberPool.add(EvidenceNumberPool.Entry(number: number, mode: mode, allocatedAt: allocatedAt))
            }
            evidenceNumberRequested = true
            lastError = nil
            evidenceNumberError = nil
            recomputePreflight()
        } catch {
            guard requestID == currentRecordID, !Task.isCancelled,
                  mode == settingsStore.ezzkAccountController.mode else { return }
            if let ezzkError = error as? EZZKError, case .serviceRejected(113, _) = ezzkError {
                evidenceNumberError = EZZKError.numberLimitMessage
                lastError = EZZKError.numberLimitMessage
            } else {
                evidenceNumberError = error.localizedDescription
                lastError = error.localizedDescription
            }
            recomputePreflight()
        }
    }

    func validate() -> [AttestationValidationError] {
        let stampTime: Date? = usesQualifiedTimestamp ? serverTimeUsed : nil
        let errors = AttestationValidator.validate(attestation,
                                                   securityElements: confirmedSecurityElements,
                                                   qualifiedTimestampTime: stampTime)
        let reviewResult = AttestationPreflight.evaluate(
            attestation,
            securityElements: securityElements,
            hasSelectedIdentity: selectedIdentityID != nil,
            mandateRequirementSatisfied: mandateRequirementSatisfied,
            inputSignatureInspection: inputSignatureInspection,
            unreviewedNonEmptyPages: unreviewedNonEmptyPages, documentPageCount: analysis.totalPages)
        let reviewErrors = reviewResult.errors.filter { !errors.contains($0) }
        let allErrors = errors + reviewErrors
        validationErrors = allErrors
        return allErrors
    }
    func authorizeAndSign(viaMobile: Bool = false) async {
        guard !externalSigningIsBusy() else { lastError = "Chevron7 už spracúva inú požiadavku na podpis."; return }
        guard !isAuthorizing else { return }
        isAuthorizing = true
        isAuthorizingViaMobile = viaMobile
        defer {
            isAuthorizing = false
            isAuthorizingViaMobile = false
            analysisProgressText = ""
        }

        lastError = nil
        validationErrors = []
        // A conversion under the order of 1. 1. 2029 whose record is already signed goes on
        // from where it stopped: no new number, time or record, and none of the checks of a
        // new authorization that read the form or the document.
        if recordFirstPending != nil {
            await authorizePendingRecordFirst(viaMobile: viaMobile)
            return
        }
        preparePreflight()
        if viaMobile, !settingsStore.ezzkAccountController.isDemoMode {
            lastError = Self.mobileOutsideDemoMessage
            return
        }
        // Local precondition before any EZZK call: a number from another EZZK mode (a demo
        // number on Produkcia, for example) was never allocated there, so nothing is signed.
        if let modeError = evidenceNumberModeError {
            evidenceNumberError = modeError
            lastError = modeError
            // Nothing is signed now; the next "Autorizovať" allocates a number in this mode.
            attestation.evidenceNumber = nil
            attestation.evidenceNumberAllocatedAt = nil
            attestation.evidenceNumberMode = nil
            recomputePreflight()
            return
        }
        // Outside Demo a real number must be backed by a real signature: the Demo signing
        // provider (no bundled engine or no card identity) would leave it without a record.
        if !settingsStore.ezzkAccountController.isDemoMode, signingProviderIsDemo {
            let message = EZZKError.demoSignatureOutsideDemo.errorDescription
            evidenceNumberError = message
            lastError = message
            recomputePreflight()
            return
        }
        // The register is the legal record of this conversion; a register this build could
        // not read would keep the row only in memory, so nothing is signed or sent.
        if let loadError = evidenceStore.loadError {
            lastError = loadError
            return
        }
        // A real card authorizes only with its mandate certificate (the phone's is checked
        // after it signs).
        if !viaMobile, !signingProviderIsDemo, !mandateRequirementSatisfied {
            lastError = Self.noMandateMessage
            return
        }
        let ezzkMode = settingsStore.ezzkAccountController.mode
        // A first look by the Mac's clock, before a number is allocated; the conversion time
        // from EZZK decides below.
        let expectedRegime = ZakoRegime.resolve(conversionTime: localNow(), mode: ezzkMode,
                                                preview: settings.zakoRecordFirstPreview)
        if let refusal = expectedRegime.refusal {
            lastError = refusal
            return
        }
        if viaMobile, expectedRegime.regime == .recordFirst {
            lastError = Self.recordFirstMobileMessage
            return
        }
        if direction == .electronicToElectronic {
            await authorizeElectronicOriginal(viaMobile: viaMobile, ezzkMode: ezzkMode, expectedRegime: expectedRegime)
            return
        }
        // The client output is read once: the whole conversion delivers what was chosen here.
        let output = settings.zakoClientOutput
        // One PDF needs the engine and a card, and is not yet run in Ostrá evidencia: refused
        // before a number is allocated.
        if output == .singlePDF,
           let refusal = ZakoSinglePDFDelivery.refusal(mode: ezzkMode, viaMobile: viaMobile,
                                                       provider: signingProvider) {
            lastError = refusal
            return
        }
        // The number is allocated here, after the card and its MQC, right before the
        // signature: never for a conversion that is not signed, so none lapses at midnight.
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
        guard viaMobile ? isMobilePreflightComplete : isPreflightComplete else { return }
        let confirmedElementsSnapshot = confirmedSecurityElements
        let securityReviewSnapshot = securityReviewStamp

        do {
            analysisProgressText = "Zisťujem dôveryhodný čas…"
            let conversionTime = try await ezzkService.serverTime()
            guard EZZKEvidenceNumberPolicy.isUsable(allocatedAt: attestation.evidenceNumberAllocatedAt,
                                                    at: conversionTime) else {
                evidenceNumberError = EZZKError.evidenceNumberExpired.errorDescription
                recomputePreflight()
                throw EZZKError.evidenceNumberExpired
            }
            // The conversion time decides the order (§ 36 ods. 3 zákona č. 305/2013 Z. z. until
            // and from 1. 1. 2029) and the form pack.
            let regime = ZakoRegime.resolve(conversionTime: conversionTime, mode: ezzkMode,
                                            preview: settings.zakoRecordFirstPreview)
            if let refusal = regime.refusal {
                lastError = refusal
                return
            }
            if viaMobile, regime.regime == .recordFirst {
                lastError = Self.recordFirstMobileMessage
                return
            }
            let deliversSinglePDF = output == .singlePDF
            serverTimeUsed = conversionTime
            attestation.conversionExecutionDateTime = conversionTime
            selectedFormPack = try formPackRepository.pack(
                for: .paperToElectronic,
                at: regime.formPackDate,
                policy: .allowUnverifiedPilot)

            // § 3 vyhlášky č. 70/2021 Z. z.: formát listiny je povinnou náležitosťou doložky.
            // Ak klasifikácia analýzy nevyplnila rozpad (napr. netypická veľkosť strany),
            // doplň A4 na výšku s odhadom počtu listov, aby validácia neprepadla.
            if attestation.paperSizeBreakdown.isEmpty {
                attestation.paperSizeBreakdown = [AttestationData.PaperSizeGroup(
                    sizeClass: .a4Portrait,
                    sheets: max(effectiveSheetCount, 1))]
            }
            let errors = validate()
            guard errors.isEmpty else {
                analysisProgressText = ""
                return
            }

            analysisProgressText = "Konvertujem do PDF/A…"
            guard let document else { throw PDFAError.emptyDocument }
            let pdfaData = try pdfaConverter.convert(document: document,
                                                     profile: selectedFormPack.outputProfile,
                                                     mode: settings.pdfaMode,
                                                     title: attestation.newDocumentName)

            // The clause fingerprints the exact bytes the client receives, so nothing may be
            // embedded or rewritten after this point (spec: Facts, fingerprint and embedding).
            let finalPDF = try pdfaConverter.normalizeForDelivery(pdfaData, title: attestation.newDocumentName)
            let pdfaCheck = PDFAValidator().validate(finalPDF, profile: selectedFormPack.outputProfile)
            guard pdfaCheck.isValid else {
                throw ComplianceValidationError(domain: "PDF/A-2b", issues: pdfaCheck.issues)
            }
            let fingerprint = AttestationClauseGenerator.sha256Hex(of: finalPDF)
            let nonEmptyPageIndices = analysis.pageAnalyses.filter { !$0.isEmpty }.map(\.pageIndex)

            analysisProgressText = "Vytváram osvedčovaciu doložku…"
            // One value names the PDF/A inside the signed container and in the clause and the
            // record (NewDocumentName), so the two are equal by construction, as in the
            // podpisuj.sk reference.
            let directory = ConversionOutputNaming.outputDirectory(
                sourceURL: sourceURL,
                preferredDirectory: outputDirectoryOverride,
                fallback: settingsStore.outputDirectory)
            var containerDocumentName = ConversionOutputNaming.containerDocumentName(
                newDocumentName: attestation.newDocumentName,
                fallback: attestation.originalDocumentName)
            // One PDF: the delivered file's name is fixed before the clause names it, so clause,
            // record and file agree; a name already taken in the folder is never reused.
            let singlePDFTarget: URL?
            if deliversSinglePDF {
                let target = ZakoSinglePDFDelivery.fixedTarget(in: directory,
                                                               containerDocumentName: containerDocumentName)
                containerDocumentName = target.lastPathComponent
                singlePDFTarget = target
            } else {
                singlePDFTarget = nil
            }
            var deliveredAttestation = attestation
            deliveredAttestation.newDocumentName = containerDocumentName
            let clause = try ZakoClauseDeliveryBuilder().build(
                finalPDF: finalPDF,
                attestation: deliveredAttestation,
                securityElements: confirmedElementsSnapshot,
                originalNonEmptyPageIndices: nonEmptyPageIndices,
                usedDevice: attestation.usedDeviceDescription,
                deliveredAsSinglePDF: deliversSinglePDF)

            // The record EZZK receives, validated before anything is signed: an invalid record
            // stops the conversion before the client container exists.
            let recordDelivery = try ZakoRecordDeliveryBuilder().build(
                model: clause.model, form: FormPackRepository.recordForm(of: selectedFormPack))

            // One PDF: the clause's readable pages, rendered from the very clause XML that is
            // attached, before anything is signed.
            let appendedClause: AppendedClause?
            if deliversSinglePDF {
                analysisProgressText = "Pripravujem strany osvedčovacej doložky…"
                appendedClause = try await ZakoSinglePDFDelivery.appendedClause(
                    clauseXML: Data(clause.clauseXML.utf8),
                    clauseXDCF: clause.clauseXDCF,
                    clauseFileName: ConversionOutputNaming.containerClauseName(evidenceNumber: attestation.evidenceNumber),
                    form: .clause_1_3,
                    renderer: clausePageRenderer)
            } else {
                appendedClause = nil
            }
            // Under the order of 1. 1. 2029 the PDF/A-3b check of the appended clause runs before
            // the record is signed.
            if regime.regime == .recordFirst, let appendedClause {
                try await checkAppendedClauseBeforeRecord(source: finalPDF, clause: appendedClause)
            }

            analysisProgressText = viaMobile ? "Čakám na podpis z mobilu…" : "Autorizujem kvalifikovaným podpisom…"
            if !viaMobile, isCertificateTypePending {
                analysisProgressText = "Overujem certifikát na karte…"
                let resolved = await middlewareInput.during(asksEIDForBOK) {
                    await signingProvider.resolveIdentities(pin: signingPIN)
                }
                guard let resolved, !resolved.isEmpty else {
                    throw SigningError.identityUnavailable
                }
                identities = resolved
                selectedIdentityID = resolved.first(where: { $0.isMandateCertificate })?.id
                    ?? resolved.first?.id
            }
            if !viaMobile, requiresMandateOverride {
                lastError = "Zvolený certifikát nie je mandátnym certifikátom pre zaručenú konverziu. Pokračovanie je možné len s výslovným override (audit záznam)."
                return
            }
            // Both signatures ask only Sectigo, in either format (`TimestampAuthority.zakoURL`).
            let stampsSignatures = usesQualifiedTimestamp
            let timestamps = zakoTimestampChoice()
            let timestampServers = timestamps.servers
            let tsaURL = timestamps.tsaURL

            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            // The card's container follows the podpisuj.sk reference: the PDF/A under its new
            // document name and the clause as "<number>.xml.xdcf". The loose names below are
            // used only by the phone route, which writes the PDF/A and the clause next to it.
            let containerFiles = ASiCEPackager().zakoContainer(
                pdfData: finalPDF,
                pdfFileName: containerDocumentName,
                dolozkaXML: clause.clauseXDCF,
                dolozkaFileName: ConversionOutputNaming.containerClauseName(evidenceNumber: attestation.evidenceNumber))
            let docFileName = ConversionOutputNaming.deliveryPDFFileName(
                in: directory,
                preferredName: outputPDFFileName())
            let xdcfTarget = ConversionOutputNaming.uniqueURL(
                in: directory,
                fileName: ConversionOutputNaming.xdcfFileName(
                    originalDocumentName: attestation.originalDocumentName,
                    pdfFileName: docFileName,
                    evidenceNumber: attestation.evidenceNumber))
            if regime.regime == .recordFirst {
                guard let identityID = selectedIdentityID, let number = attestation.evidenceNumber else {
                    throw SigningError.identityUnavailable
                }
                let pending = RecordFirstPending(
                    recordID: currentRecordID,
                    stage: .awaitingEZZK,
                    direction: .paperToElectronic,
                    originalFingerprints: nil,
                    // The row is looked up in the EZZK that allocated the number.
                    mode: attestation.evidenceNumberMode ?? ezzkMode,
                    evidenceNumber: number,
                    conversionTime: conversionTime,
                    finalPDF: finalPDF,
                    fingerprint: fingerprint,
                    containerDocumentName: containerDocumentName,
                    containerFiles: containerFiles,
                    directory: directory,
                    stampsSignatures: stampsSignatures,
                    timestampServers: timestampServers,
                    tsaURL: tsaURL,
                    attestation: attestation,
                    clientOutput: deliversSinglePDF ? .singlePDF : .asicContainer,
                    appendedClause: appendedClause,
                    fixedTarget: singlePDFTarget,
                    clientTimestampServers: timestampServers,
                    clientTSAURL: tsaURL)
                let formPack = selectedFormPack
                let securityReview = securityReviewSnapshot
                let securityElementCount = confirmedElementsSnapshot.count
                try await startRecordFirst(pending, recordDelivery: recordDelivery, identityID: identityID) {
                    EvidenceRecord(
                        id: pending.recordID,
                        status: .signed,
                        direction: .paperToElectronic,
                        originalName: pending.attestation.originalDocumentName,
                        newDocumentName: pending.containerDocumentName,
                        evidenceNumber: pending.evidenceNumber,
                        fingerprintSHA256Hex: pending.fingerprint,
                        attestationXML: recordDelivery.recordXML,
                        conversionTime: pending.conversionTime,
                        performingPersonName: pending.attestation.performingPerson.fullName,
                        securityElementCount: securityElementCount,
                        totalPages: analysis.totalPages,
                        totalSheets: pending.attestation.numberOfSheets,
                        formPack: FormPackStamp(pack: formPack),
                        securityReview: securityReview,
                        ezzkMode: pending.mode,
                        evidenceNumberAllocatedAt: pending.attestation.evidenceNumberAllocatedAt,
                        clientOutput: pending.clientOutput,
                        // Revision 1 of the one PDF is the fingerprinted PDF/A: a reader cuts it here.
                        revisionOneLength: pending.clientOutput == .singlePDF ? pending.finalPDF.count : nil)
                }
                return
            }
            let signed: SignedConversionResult
            if viaMobile {
                // avm-server rejects unsigned ASiC-E input (422 "Level can't be empty if document
                // is not signed yet"), so the phone signs only the final PDF/A and the server wraps
                // it into a fresh ASiC-E. The clause XDC is not part of that container: it is written
                // next to it below, unsigned, with the PDF/A. Carrying the clause on the mobile
                // route is still open. The PDF/A goes up under the name the clause gives it.
                let upload = AVMUploadRequest(
                    filename: containerDocumentName,
                    data: finalPDF,
                    mimeType: AVMUploadRequest.pdfMimeType,
                    level: .xades(timestamp: includeQualifiedTimestamp),
                    container: .asicE)
                let document = try await mobileSigning.sign(upload)
                guard AVMResultMapper.isMandate(signers: document.signers ?? []) else {
                    lastError = Self.mobileMandateRefusalMessage
                    return
                }
                signed = try AVMResultMapper.conversionResult(from: document,
                                                              outputFormat: .attachedASIC,
                                                              uploadedPDF: finalPDF)
            } else {
                guard let identityID = selectedIdentityID else {
                    throw SigningError.identityUnavailable
                }
                if let appendedClause {
                    // The engine appends the clause to the PDF/A and signs the whole as PAdES.
                    signed = try await middlewareInput.during(asksEIDForBOK) {
                        try await signingProvider.sign(SigningRequest(
                            pdfData: finalPDF,
                            identityID: identityID,
                            includeTimestamp: stampsSignatures,
                            tsaURL: tsaURL,
                            outputFormat: .embeddedPAdES,
                            pin: signingPIN.isEmpty ? nil : signingPIN,
                            filename: containerDocumentName,
                            timestampServers: timestampServers,
                            appendedClause: appendedClause))
                    }
                } else {
                    signed = try await middlewareInput.during(asksEIDForBOK) {
                        try await signingProvider.sign(SigningRequest(
                            pdfData: finalPDF,
                            identityID: identityID,
                            includeTimestamp: stampsSignatures,
                            tsaURL: tsaURL,
                            pin: signingPIN.isEmpty ? nil : signingPIN,
                            extraFiles: containerFiles,
                            filename: containerDocumentName,
                            signsExtraFilesAsDataObjects: true,
                            timestampServers: timestampServers))
                    }
                }
            }

            if deliversSinglePDF {
                // The clause fingerprints the PDF/A, so the signed file must begin with exactly
                // those bytes (revision 1) and carry the clause and signature after them.
                guard Self.singlePDFKeepsSource(signed, source: finalPDF) else {
                    throw SigningError.signingFailed(Self.singlePDFPrefixChangedMessage)
                }
            }
            if let asic = signed.asicData {
                let containerCheck = ASiCEContainerVerifier().verify(asic)
                guard containerCheck.isValid else {
                    throw ComplianceValidationError(domain: "ASiC-E kontajner",
                                                    issues: containerCheck.issues)
                }
            }
            // The signed client documents carry the number in their clause from here on, so
            // it is used whatever happens to the record: the pool never offers it again.
            if let number = attestation.evidenceNumber {
                evidenceNumberPool.remove(number, mode: attestation.evidenceNumberMode)
            }
            // The details just signed into the clause become the active profile, so the next
            // conversion starts with them instead of asking for them again.
            saveProfileFromForm()

            analysisProgressText = "Ukladám a zapisujem do evidencie…"
            // The card's ASiC-E holds the PDF/A and the clause, signed together, so it is the one
            // file the client gets. The phone's container holds the PDF/A alone, so there the
            // PDF/A and the clause are also written and the PDF/A is what is delivered.
            // Outputs are made unique, so neither the source nor an earlier output is replaced.
            let deliveredTarget: URL
            let pdfFileName: String
            if let singlePDFTarget {
                // The name was fixed before the clause; should a file have taken it meanwhile,
                // the PDF goes beside it under a unique name and never replaces it.
                deliveredTarget = try Self.writeWithoutOverwriting(signed.pdfData, preferred: singlePDFTarget)
                pdfFileName = containerDocumentName
            } else if !viaMobile, let asic = signed.asicData {
                deliveredTarget = ConversionOutputNaming.uniqueURL(
                    in: directory,
                    fileName: ConversionOutputNaming.asicFileName(pdfFileName: containerDocumentName))
                try asic.write(to: deliveredTarget, options: [.atomic])
                pdfFileName = containerDocumentName
            } else {
                deliveredTarget = directory.appendingPathComponent(docFileName)
                try signed.pdfData.write(to: deliveredTarget, options: [.atomic])
                try clause.clauseXDCF.write(to: xdcfTarget, options: [.atomic])
                if let asic = signed.asicData {
                    let asicTarget = ConversionOutputNaming.uniqueURL(
                        in: directory,
                        fileName: ConversionOutputNaming.asicFileName(pdfFileName: docFileName))
                    try asic.write(to: asicTarget, options: [.atomic])
                }
                pdfFileName = docFileName
            }
            DocumentLibrary.noteOwn(deliveredTarget)
            outputDirectory = directory

            var record = EvidenceRecord(
                id: currentRecordID,
                status: .signed,
                direction: .paperToElectronic,
                originalName: attestation.originalDocumentName,
                newDocumentName: containerDocumentName,
                evidenceNumber: attestation.evidenceNumber,
                fingerprintSHA256Hex: fingerprint,
                attestationXML: recordDelivery.recordXML,
                conversionTime: conversionTime,
                performingPersonName: attestation.performingPerson.fullName,
                securityElementCount: confirmedElementsSnapshot.count,
                totalPages: analysis.totalPages,
                totalSheets: attestation.numberOfSheets,
                pdfFileName: pdfFileName,
                deliveredFileName: deliveredTarget.lastPathComponent,
                deliveredToFallbackFolder: ConversionOutputNaming.deliveredToFallback(
                    outputDirectory: directory, fallback: settingsStore.outputDirectory, sourceURL: sourceURL),
                formPack: FormPackStamp(pack: selectedFormPack),
                securityReview: securityReviewSnapshot,
                ezzkMode: attestation.evidenceNumberMode ?? settingsStore.ezzkAccountController.mode,
                evidenceNumberAllocatedAt: attestation.evidenceNumberAllocatedAt,
                clientOutput: deliversSinglePDF ? .singlePDF : .asicContainer,
                // Revision 1 of the one PDF is the fingerprinted PDF/A: a reader cuts it here.
                revisionOneLength: deliversSinglePDF ? finalPDF.count : nil)

            // The row is registered before the record is signed, so a crash or force-quit
            // during the second signature still leaves it in the register. The status
            // checker holds it until the record is signed or has failed (see
            // `EZZKStatusChecker.hold`); every later write updates this same row.
            let rowID = record.id
            let held = settingsStore.statusChecker.hold(rowID)

            // The record is signed with the same card into its own container. The phone route
            // (Demo only) has no card identity, so its row stays unsigned (the coordinator says so).
            do {
                defer { if held { settingsStore.statusChecker.release(rowID) } }
                guard saveDeliveredRecord(record, signed: signed, deliveredTarget: deliveredTarget) else { return }
                if !viaMobile, let identityID = selectedIdentityID {
                    analysisProgressText = "Podpisujem záznam o konverzii…"
                    do {
                        // A second BOK window: the record takes its own signature.
                        let signedRecord = try await middlewareInput.during(asksEIDForBOK) {
                            try await signingProvider.sign(SigningRequest(
                                pdfData: recordDelivery.recordXDCF,
                                identityID: identityID,
                                includeTimestamp: stampsSignatures,
                                tsaURL: tsaURL,
                                pin: signingPIN.isEmpty ? nil : signingPIN,
                                filename: recordDelivery.entryName,
                                timestampServers: timestampServers,
                                signsAsRecordContainer: true))
                        }
                        guard let asic = signedRecord.asicData else {
                            throw SigningError.signingFailed("Podpis záznamu nevrátil kontajner ASiC-E.")
                        }
                        let recordCheck = ASiCEContainerVerifier().verify(asic)
                        guard recordCheck.isValid else {
                            throw ComplianceValidationError(domain: "Kontajner záznamu o konverzii",
                                                            issues: recordCheck.issues)
                        }
                        // The register keeps the only copy: submission reads it, and the Register
                        // saves it for the advocate ("Uložiť záznam…"); without it the row cannot be sent.
                        record.recordContainerPath = try evidenceStore.storeRecordContainer(asic, for: record.id)
                    } catch {
                        // The client outputs above stay: the conversion is delivered, but its
                        // record must be signed again, so nothing is sent.
                        record.status = .recordUnsigned
                        record.ezzkResultDescription = error.localizedDescription
                        guard saveDeliveredRecord(record, signed: signed, deliveredTarget: deliveredTarget) else { return }
                        submissionStatus = .recordUnsigned
                        lastError = Self.recordUnsignedMessage(error)
                        result = signed
                        step = .done
                        return
                    }
                }
                guard saveDeliveredRecord(record, signed: signed, deliveredTarget: deliveredTarget) else { return }
            }

            analysisProgressText = "Odosielam záznam do EZZK…"
            await sendRecord(record.id)

            result = signed
            step = .done
        } catch {
            if let avmError = error as? AVMError, avmError == .cancelled {
                return
            }
            lastError = error.localizedDescription
        }
    }

    /// The client file is already on disk. Keep it accessible even if the register rejects the write.
    func saveDeliveredRecord(_ record: EvidenceRecord, signed: SignedConversionResult, deliveredTarget: URL,
                             canRegister: Bool = true) -> Bool {
        guard canRegister, evidenceStore.upsert(record) else {
            unregisteredDelivery = deliveredTarget
            let stored = evidenceStore.record(id: record.id)
            submissionStatus = stored?.status
            let reason = evidenceStore.loadError ?? "Zmenu sa nepodarilo uložiť do registra konverzií."
            var message = "Podpísaný výstup je uložený ako „\(deliveredTarget.lastPathComponent)“. \(reason)"
            if let path = record.recordContainerPath, stored?.recordContainerPath != path {
                message += " Podpísaný záznam sa neodoslal. Je uložený v priečinku aplikácie ako Evidence/\(path)."
            }
            lastError = message
            result = signed
            step = .done
            return false
        }
        return true
    }

    /// "Odoslať do EZZK" on the Done screen: sends this conversion's row again (an unknown
    /// outcome is looked up first, never resent blindly).
    func retryQueuedSubmission() async {
        await sendRecord(currentRecordID)
    }

    /// "Overiť v EZZK" on the Done screen: looks this conversion's record up in EZZK.
    func verifyRecordInEZZK() async {
        apply(await settingsStore.statusChecker.verify(id: currentRecordID))
    }

    /// Sends one register row through the app's status checker, which applies the
    /// submission coordinator's rules (late rows marked, unknown outcomes looked up first,
    /// a row only ever sent to the EZZK that allocated its number) and keeps the Register
    /// and the periodic check off the row meanwhile.
    func sendRecord(_ id: UUID) async {
        apply(await settingsStore.statusChecker.submit(id: id))
    }

    private func apply(_ result: EZZKStatusChecker.RowResult) {
        switch result {
        case .refused(let reason):
            submissionStatus = evidenceStore.record(id: currentRecordID)?.status ?? submissionStatus
            lastError = reason
        case .row(let record):
            submissionStatus = record.status
            switch record.status {
            case .acceptedForProcessing, .processed:
                lastError = nil
            default:
                lastError = record.ezzkResultDescription
            }
        }
    }

    func saveTemplate() {
        let url = templatesDirectory().appendingPathComponent("\(sanitizedBaseName()).zako-template.json")
        do {
            let data = try JSONEncoder.pretty.encode(attestation)
            try data.write(to: url, options: [.atomic])
        } catch {
            lastError = "Šablónu sa nepodarilo uložiť: \(error.localizedDescription)"
        }
    }

    func loadLatestTemplate() {
        let directory = templatesDirectory()
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                       includingPropertiesForKeys: [.contentModificationDateKey]),
              let latest = files.filter({ $0.pathExtension == "json" })
                  .sorted(by: { lhs, rhs in
                      let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                      let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                      return l > r
                  }).first,
              let data = try? Data(contentsOf: latest),
              let template = try? JSONDecoder.standard.decode(AttestationData.self, from: data) else {
            return
        }
        attestation = template
        attestation.originConfirmed = false
        attestation.noSecurityElementsConfirmed = false
        attestation.evidenceNumber = nil
        attestation.evidenceNumberAllocatedAt = nil
        attestation.evidenceNumberMode = nil
        evidenceNumberRequested = false
        evidenceNumberError = nil
        preflightErrors = []
    }

    /// After EZZK refused a record-first record, or its row or signature is gone, the next
    /// attempt is a new conversion record: a new register row (the refused one stays in the
    /// Register as it is) and a new evidence number, since EZZK may have consumed the old one.
    func startNewRecordAttempt() {
        discardRecordFirstPending()
        attestation.evidenceNumber = nil
        attestation.evidenceNumberAllocatedAt = nil
        attestation.evidenceNumberMode = nil
        currentRecordID = UUID()
    }

    /// Loads a stored record-first conversion at the authorize step, where "Dokončiť konverziu"
    /// signs its clause and client document with the card. Unfinished work in this session is
    /// replaced only when the caller confirmed it (`discardingCurrentWork`).
    func openPendingConversion(id: UUID, discardingCurrentWork: Bool = false) -> PendingOpenResult {
        guard let pending = settingsStore.recordFirstPendingStore.pending(id: id) else { return .missing }
        if isAuthorizing || isResolvingCertificate || cardPrompt != nil { return .busy }
        if attachedPendingID == id {
            if step == .done { step = .authorize }
            return .opened
        }
        if !discardingCurrentWork, hasUnfinishedWork { return .needsDiscardConfirmation }
        resetSession(keepingProfile: true)
        direction = pending.direction
        attestation = pending.attestation
        currentRecordID = pending.recordID
        attachedPendingID = pending.recordID
        isLoadedPendingConversion = true
        submissionStatus = evidenceStore.record(id: pending.recordID)?.status
        step = .authorize
        return .opened
    }

    /// A document is open past intake and the conversion is not done: opening another one
    /// would throw that work away. No evidence number is allocated before authorization.
    var hasUnfinishedWork: Bool {
        // A stored conversion at its authorize step loses nothing: it stays in the store.
        if recordFirstPending != nil, step == .authorize { return false }
        return switch step {
        case .intake, .done: false
        default: true
        }
    }

    func saveProfileFromForm() {
        let profile = attestation.performingPerson
        profilePersister?(profile)
    }

    func activeProfile() -> AdvocateProfile {
        if let id = settings.activeProfileID,
           let profile = settings.profiles.first(where: { $0.id == id }) {
            return profile
        }
        return settings.profiles.first ?? .empty
    }

    var unconfirmedNonEmptyPages: [Int] {
        analysis.pageAnalyses
            .filter { !$0.isEmpty && !reviewedNonEmptyPages.contains($0.pageIndex) }
            .map(\.pageIndex)
    }

func resetSession(keepingProfile: Bool) {
        resettingSecurityReview = true
        defer { resettingSecurityReview = false }
        if sourceAccessIsActive, let sourceURL {
            sourceURL.stopAccessingSecurityScopedResource()
            sourceAccessIsActive = false
        }
        let profile = keepingProfile ? attestation.performingPerson : AdvocateProfile.empty
        step = .intake
        sourceURL = nil
        document = nil
        documentData = nil
        analysisUsedLearning = nil
        analysis = .empty()
        cloudConsentRequest = nil
        blankPagesWithConfirmedElements = []
        securityElements = []
        reviewedNonEmptyPages = []
        activeTool = nil
        previewPageIndex = 0
        lastDeletedElement = nil
        selectedElementID = nil
        attestation = AttestationData(performingPerson: profile)
        sheetMethod = .duplexEstimate
        identities = []
        readerAnswered = false
        selectedIdentityID = nil
        allowNonMandateOverride = false
        mandateOverrideIdentityID = nil
        evidenceNumberRequested = false
        evidenceNumberError = nil
        fetchingEvidenceNumber = false
        evidenceRequestID = nil
        isAuthorizing = false
        isAnalyzing = false
        analysisProgressText = ""
        suggestedDocumentKind = nil
        preflightErrors = []
        validationErrors = []
        submissionStatus = nil
        result = nil
        outputDirectory = nil
        unregisteredDelivery = nil
        outputDirectoryOverride = nil
        sourceNameOverride = nil
        lastError = nil
        analysisWarning = nil
        serverTimeUsed = nil
        inputSignatureInspection = .unavailable(
            detail: "Kontrola podpisov ešte neprebehla.")
        reviewUpdatedAt = nil
        // A new document leaves a waiting conversion to the background watcher.
        detachRecordFirstPending()
        resetElectronicOriginal()
        currentRecordID = UUID()
    }

    private func sanitizedBaseName() -> String {
        let raw = attestation.newDocumentName.isEmpty
            ? attestation.originalDocumentName
            : attestation.newDocumentName
        let cleaned = ASiCEPackager.sanitizedFileName(raw)
        return cleaned.isEmpty ? "konverzia" : cleaned
    }

    func outputPDFFileName() -> String {
        ConversionOutputNaming.pdfFileName(
            originalDocumentName: sourceNameOverride
                ?? sourceURL?.deletingPathExtension().lastPathComponent
                ?? attestation.originalDocumentName,
            requestedDocumentName: attestation.newDocumentName)
    }

    func templatesDirectory() -> URL {
        let url = settingsStore.templatesDirectory
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Placeholder used only to compute the default identifier before the first analysis.
private struct NoOpClassifier: ElementClassifying {
    func classify(crop: CGImage, hint: SecurityElement.Kind?) async throws -> ElementJudgement { .unsure }
}

extension ZakoSessionStore {
    /// Moves files of a container with several files, which sets the order of the new
    /// document's pages and of the originals in the clause and the record. Refused while
    /// authorizing, so what is signed is what was shown.
    func moveE2EFile(from source: IndexSet, to destination: Int) {
        guard !isAuthorizing, let original = electronicOriginal, original.kind == .asicEMultiple,
              source.allSatisfy({ original.files.indices.contains($0) }),
              (0...original.files.count).contains(destination) else { return }
        var order = original.files.map(\.entryName)
        order.move(fromOffsets: source, toOffset: destination)
        guard order != original.files.map(\.entryName) else { return }
        electronicOriginal = original.reordered(entryNames: order)
    }
}
