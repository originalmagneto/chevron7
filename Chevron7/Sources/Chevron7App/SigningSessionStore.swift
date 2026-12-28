// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CryptoKit
import Foundation
import PDFKit
import SwiftUI
import Chevron7Kit

@MainActor
@Observable
final class SigningSessionStore {
    enum Step: Int, CaseIterable { case intake = 0, prepare = 1, done = 2 }

    var step: Step = .intake
    var sourceURL: URL? {
        // A clause belongs to the container it was chosen for.
        didSet { if oldValue != sourceURL { authorizationClause = nil } }
    }
    /// The SAK clause (uznesenie P SAK č. 20/6/2026, čl. 8 písm. b) the advocate adds to the
    /// open container: it joins the client's signed files and the advocate's signature covers
    /// them all. Held in memory; the client's file is never rewritten.
    private(set) var authorizationClause: AuthorizationContainer.Clause?
    private var reviewedDigest: SHA256.Digest?
    var document: PDFDocument? {
        didSet { documentGeneration &+= 1 }
    }
    /// Changes every time the store opens or clears a document, also when the same file opens
    /// again. The signing screen keys its per-document setup on it: an id built from
    /// `document?.dataRepresentation()` serialized the whole PDF on every body evaluation.
    private(set) var documentGeneration = 0
    var analysis: DocumentAnalysis = .empty()
    var isAnalyzing = false

    var identities: [SigningIdentityInfo] = []
    var selectedIdentityID: String?

    /// The QTS switch. With the card it also puts a qualified timestamp inside the signed data
    /// (§ 23 ods. 1 písm. b) zákona č. 305/2013 Z. z.), see `addsContentTimestamp(viaMobile:)`.
    /// This and the format, stamp and PDF/A choices below are remembered in
    /// `AppSettings.signingPreferences` whenever the person changes them.
    var includeQualifiedTimestamp = true {
        didSet { rememberPreferences { $0.qualifiedTimestamp = includeQualifiedTimestamp } }
    }
    var includeVisibleSignature = false {
        didSet { rememberPreferences { $0.visibleSignature = includeVisibleSignature } }
    }
    /// Set when a card signature needs a PIN nobody entered; the window asks for it in a sheet.
    var isAskingForSigningPIN = false
    var convertToPDFA = false {
        didSet { rememberPreferences { $0.convertToPDFA = convertToPDFA } }
    }
    var outputFormat: SigningOutputFormat = .attachedASIC {
        didSet { rememberPreferences { $0.format = .init(outputFormat) } }
    }
    /// Set while the source document, not the person, changes a choice above: a signed PDF
    /// forcing PAdES, a container forcing ASiC-E, a stamp that cannot be drawn on it.
    @ObservationIgnored private var appliesSourceConstraint = false
    var signingPIN = "" {
        didSet {
            guard oldValue != signingPIN, batchPhase == .ready || batchPhase == .preflighting else { return }
            invalidateBatchWork()
            batchSettingsSnapshot = nil
            batchOptionsError = nil
            batchPIN = nil
            batchPhase = .idle
            lastError = "PIN sa zmenil. Dávku znova skontrolujte pred spustením."
        }
    }
    var signaturePage: Int = 0
    var signatureRect = NormalizedRect(x: 0.58, y: 0.80, width: 0.30, height: 0.09)

    var isSigning = false
    var statusText = ""
    var result: SignedConversionResult?
    /// The completed operation must not start describing the next card in the reader.
    private(set) var resultIdentity: SigningIdentityInfo?
    var outputDirectory: URL?
    var lastError: String?
    let mobileSigning: MobileSigningCoordinator
    var agpKeyStore: any AGPKeyStoring = AGPKeyStore()
    /// Which path the current `sign` run uses; drives the button labels.
    private(set) var isSigningViaMobile = false
    /// Whether the last signature from `sign` carries a qualified timestamp, for the result screen.
    private(set) var lastSignatureTimestamped = false
    /// What a person sees on the page of the result. Nil for a container or an output reopened later.
    private(set) var lastVisualMark: VisualMarkOutcome?
    /// Whether the last signature from `sign` asked for a timestamp inside the signed data.
    private(set) var lastSignatureContentTimestamped = false
    /// How the phone signed the last document, nil when the card did; the done screen
    /// names the phone service's timestamp instead of the Settings authority then.
    private(set) var lastMobileSigningMethod: MobileSigningMethod?
    /// The client's verified signature is saved, but the connection ended before the receipt.
    private(set) var clientMissedReceipt = false
    /// The engine's verdict on the last signature's timestamp, when it judged one.
    private(set) var lastTimestampQualification: TimestampQualification?
    /// The authority the last card signature asked for its timestamps, as the done screen names it.
    private(set) var lastTimestampAuthority: TimestampAuthority?
    /// The last verdict per timestamp authority URL in this app run, shown under the pickers.
    private(set) var timestampQualificationByAuthority: [String: TimestampQualification] = [:]
    /// Moves the keyboard to the eID client's BOK window while the engine waits for it.
    @ObservationIgnored var middlewareInput: any MiddlewareInputHandoff = EIDKeyboardHandoff.shared
    @ObservationIgnored private(set) lazy var existingTrees = SignatureTreeLoader(provider: signingProvider)
    @ObservationIgnored private(set) lazy var resultTrees = SignatureTreeLoader(provider: signingProvider)
    var existingSignatureState: SignatureTreeState {
        get { existingTrees.state }
        set { existingTrees.show(newValue) }
    }
    var resultSignatureState: SignatureTreeState { resultTrees.state }
    /// Top-level signatures, for callers that predate the tree.
    var existingSignatures: [DocumentSignatureInfo] { existingSignatureState.tree.signatures }
    var resultSignatures: [DocumentSignatureInfo] { resultSignatureState.tree.signatures }
    /// The signature this session added, which the done screen describes (F14).
    var resultAddedSignature: DocumentSignatureInfo? {
        SignatureBannerModel.addedSignature(existing: existingSignatureState, result: resultSignatureState.tree)
    }
    var isInspectingSignatures: Bool { existingSignatureState.phase == .inspecting }
    var existingValidationTask: Task<Void, Never>? { existingTrees.validationTask }
    var resultValidationTask: Task<Void, Never>? { resultTrees.validationTask }
    /// Read from the loaded file's bytes, so it holds with every provider.
    private(set) var sourceSignatureKind: ExistingSignatureGuard.Source = .unsignedPDF
    private(set) var sourceByteCount = 0
    /// Asks the iPhone's own rules about an open container. Replaced in tests.
    @ObservationIgnored var checkContainer: (Data) async -> NearbyVerification.Refusal? = {
        await NearbyVerification.refusal(of: $0, executable: NearbyVerification.bundledHelper)
    }
    /// Set while a container is open. Nil in `containerVerdict` means that the check still runs.
    @ObservationIgnored private(set) var containerCheck: Task<Void, Never>?
    private enum ContainerVerdict: Equatable { case allowed, refused(NearbyVerification.Refusal) }
    private var containerVerdict: ContainerVerdict?
    /// A signed PDF or a container is signed as it is: no PDF/A and no stamp baked into it.
    var preservesSourceBytes: Bool { sourceSignatureKind != .unsignedPDF }
    /// Only the engine draws a stamp without rewriting the PDF, as part of a PAdES signature.
    var bakedVisualStampIsBlocked: Bool {
        preservesSourceBytes && outputFormat == .attachedASIC
    }
    var signedOutputURL: URL?
    var signedPreviewDocument: PDFDocument?
    var pdfaPrepared = false
    var pdfaAfterSign = false

    /// What the preview shows as the mark: a picture, or the name with the time when the person
    /// chose that. Nil means that nothing goes into the PDF, whatever the switch says.
    var visualMarkArtwork: VisualMarkArtwork?
    var visualPlacement: VisibleSignaturePlacement?
    /// See `SigningSessionStore+VisualMark`.
    var visualMark: SignaturePlacementState?
    /// The app found the place. In a batch every other document then gets its own.
    var visualPlacementIsAutomatic = false
    var visualMarkAspect: CGFloat = 1
    /// Page count of the document the stamp was placed on. A batch reads it to tell
    /// "the last page" from "page N" when its documents have other lengths.
    var visualPlacementPageCount: Int?
    var visualSignatureLayout: VisibleSignatureLayout = .compact
    /// Hidden text or files of the open PDF that drawing its pages again would lose.
    private(set) var visualMarkObstacle: VisualMarkObstacle?

    var queue: [SigningQueueItem] = []
    var selectedQueueID: UUID?

    var batchPhase: BatchPhase = .idle
    var batchItems: [BatchItem] = []
    /// Every written file once: documents signed into one container share it.
    var batchOutputs: [URL] {
        var seen = Set<URL>()
        return batchItems.compactMap(\.outputURL).filter { seen.insert($0).inserted }
    }
    var batchCompletedCount = 0
    var batchFailedCount = 0
    var batchCurrentIndex: Int?
    /// The person asked to stop once the document being signed is written
    /// (`stopBatchAfterCurrent`); nothing after it starts.
    private(set) var batchStopsAfterCurrent = false
    var batchErrorDecisionRequest: BatchFailureDecisionRequest?
    private(set) var batchSettingsSnapshot: BatchSettingsSnapshot?
    /// Name of the shared ASiC-E container, without extension. Empty means the default.
    var batchContainerName = ""
    /// The default `batchContainerName` of the current batch, `<first document>_podpisane`.
    private(set) var batchContainerDefaultName = ""
    /// Why the current options cannot be signed; the batch stays ready and cannot start.
    private(set) var batchOptionsError: String?
    private var batchPIN: String?
    private var batchGeneration = UUID()
    private var batchDecisionContinuation: CheckedContinuation<BatchFailureDecision, Never>?

    struct SigningQueueItem: Identifiable, Hashable {
        enum Status: Hashable {
            case ready
            case signing
            case signed
            case failed
            case unconfirmed
        }
        let id: UUID
        var url: URL
        var displayName: String
        var status: Status
        var signedOutputURL: URL?
        var errorMessage: String?

        init(id: UUID = UUID(), url: URL, displayName: String? = nil,
             status: Status = .ready, signedOutputURL: URL? = nil, errorMessage: String? = nil) {
            self.id = id
            self.url = url
            self.displayName = displayName ?? url.lastPathComponent
            self.status = status
            self.signedOutputURL = signedOutputURL
            self.errorMessage = errorMessage
        }
    }
    enum BatchPhase: Equatable {
        case idle
        case preflighting
        case ready
        case signing
        case completed
        case cancelled
    }

    enum BatchFailureDecision {
        case continueBatch
        case stopBatch
    }

    enum BatchItemState: Equatable {
        case pending
        case signing
        case signed
        case failed
        case skipped
        case cancelled
    }

    struct BatchCounts: Equatable {
        var pending = 0
        var signed = 0
        // Progress groups confirmed failures and unknown outcomes. The summary,
        // export and retry action distinguish them.
        var failed = 0
        var unconfirmed = 0
        var retryable: Int { failed - unconfirmed }
        var skipped = 0
        var cancelled = 0
    }

    /// Take one snapshot for the labels, progress bar and accessibility values.
    /// Read the state and outcome flag without copying documents into filtered arrays.
    var batchCounts: BatchCounts {
        let items = batchItems
        var counts = BatchCounts()
        for index in items.indices {
            switch items[index].state {
            case .pending: counts.pending += 1
            case .signing: break
            case .signed: counts.signed += 1
            case .failed:
                counts.failed += 1
                if items[index].signatureUnconfirmed { counts.unconfirmed += 1 }
            case .skipped: counts.skipped += 1
            case .cancelled: counts.cancelled += 1
            }
        }
        return counts
    }

    private func updateBatchCounts() {
        let counts = batchCounts
        batchCompletedCount = counts.signed
        batchFailedCount = counts.failed
    }

    struct BatchItem: Identifiable, Hashable {
        let id: UUID
        let displayName: String
        let url: URL
        var state: BatchItemState
        /// A failed job may still have reached the card. Only a confirmed failure can be retried in bulk.
        var signatureUnconfirmed = false
        var canRetry: Bool { state == .failed && !signatureUnconfirmed }
        var errorMessage: String?
        var outputURL: URL?
        var plannedOutputURL: URL?
        var inputSignatureState: InputSignatureInspectionResult.State?
        var inputSignatureDetail: String?
        var reviewedDigest: SHA256.Digest?
        /// The page that takes the visible stamp in this document, resolved by the preflight.
        var stampPageIndex: Int?
        /// Says where the stamp goes when that differs from the place chosen in the preview.
        var stampNote: String?
        /// The person chose to sign this document without the visible stamp.
        var stampOmitted = false
        /// The document failed only because it cannot take the stamp: the row offers to
        /// sign it without one.
        var stampUnavailable = false
        /// Why the mark cannot go into an ASiC-E, where the pages are drawn again.
        var stampObstacle: String?
        /// Its bytes stay as they are, so only a PAdES can add the mark.
        var isSignedPDF = false
        /// Where the mark goes in this document, found once by the check.
        var stampPlan: StampPlan?

        struct StampPlan: Hashable {
            var pageIndex: Int
            var rect: NormalizedRect
            var note: String?
            var error: String?
        }

        init(
            id: UUID,
            displayName: String,
            url: URL,
            state: BatchItemState = .pending,
            errorMessage: String? = nil,
            outputURL: URL? = nil,
            plannedOutputURL: URL? = nil,
            inputSignatureState: InputSignatureInspectionResult.State? = nil,
            inputSignatureDetail: String? = nil
        ) {
            self.id = id
            self.displayName = displayName
            self.url = url
            self.state = state
            self.errorMessage = errorMessage
            self.outputURL = outputURL
            self.plannedOutputURL = plannedOutputURL
            self.inputSignatureState = inputSignatureState
            self.inputSignatureDetail = inputSignatureDetail
        }

        var plannedOutputLabel: String? {
            plannedOutputURL?.lastPathComponent
        }
    }

    struct BatchFailureDecisionRequest: Identifiable, Equatable {
        let itemID: UUID
        let displayName: String
        let title: String
        let errorMessage: String

        var id: UUID { itemID }
    }

    struct BatchSettingsSnapshot: Sendable, Equatable {
        // The options below can change while the batch is ready (`refreshReadyBatchOptions`);
        // the certificate and the visual stamp are fixed by the preflight.
        var outputFormat: SigningOutputFormat
        var asicPackaging: AppSettings.BatchASiCPackaging
        /// The shared container's file name without extension, only for a combined ASiC-E.
        var containerStem: String?
        var includeQualifiedTimestamp: Bool
        var includeContentTimestamp: Bool = false
        var tsaURL: String?
        var convertToPDFA: Bool
        var pdfaMode: PDFAConversionMode
        let selectedIdentityID: String
        let identityLabel: String
        let identityIsQualified: Bool
        let includeVisibleSignature: Bool
        let visualMarkArtwork: VisualMarkArtwork?
        let visualPlacement: VisibleSignaturePlacement?
        let visualSignatureLayout: VisibleSignatureLayout
        let signaturePage: Int
        let signatureRect: NormalizedRect
    }

    let signingProvider: any QualifiedSigningProviding
    let settingsStore: AppSettingsStore
    let recentDocumentStore: RecentDocumentStore
    /// Optional so existing tests can build the store without a history.
    var signedDocumentStore: SignedDocumentStore?
    let outputService = OutputService()
    let stamper = VisibleSignatureStamper()

    var settings: AppSettings { settingsStore.settings }

    /// The authority signatures use: the stored selection while the list offers it, so a
    /// retired non-qualified one never reaches the engine and the pickers never show blank.
    var selectedTSAURL: String {
        get { settingsStore.settings.activeTSA.url }
        set {
            var next = settingsStore.settings
            next.selectedTSAURL = newValue
            settingsStore.settings = next
        }
    }

    /// The authority a signature in `format` uses for the current choice: an ASiC-E never gets
    /// BOSA, whose timestamp slovensko.sk does not see in XAdES, and takes Sectigo instead.
    /// A PDF signed together with others takes BOSA instead of Sectigo (`documentCount`).
    func timestampAuthority(for format: SigningOutputFormat, documentCount: Int = 1) -> TimestampAuthority {
        settings.timestampAuthority(signsXAdES: format == .attachedASIC, inBatch: documentCount > 1)
    }

    /// The authority URL the next signature in the current format sends to the engine.
    var signatureTSAURL: String { timestampAuthority(for: outputFormat).url }

    /// Shown under the pickers while BOSA is chosen and the format is ASiC-E.
    var timestampAuthoritySubstitutionNote: String? {
        outputFormat == .attachedASIC && TimestampAuthority.isUnseenInXAdES(selectedTSAURL)
            ? TimestampAuthority.xadesSubstitutionNote : nil
    }

    /// Shown under the picker of a batch: which authority it really asks, and Sectigo's limit.
    var batchTimestampAuthorityNote: String? {
        guard batchItems.count > 1 else { return timestampAuthoritySubstitutionNote }
        let authority = timestampAuthority(for: outputFormat, documentCount: batchItems.count)
        if outputFormat == .embeddedPAdES {
            return authority.url == selectedTSAURL ? nil : TimestampAuthority.batchSubstitutionNote
        }
        guard TimestampAuthority.isSectigoQualified(authority.url), batchASiCPackaging == .perDocument else {
            return timestampAuthoritySubstitutionNote
        }
        return [timestampAuthoritySubstitutionNote, TimestampAuthority.batchContainersNote]
            .compactMap { $0 }.joined(separator: " ")
    }

    var batchASiCPackaging: AppSettings.BatchASiCPackaging {
        get { settingsStore.settings.batchASiCPackaging }
        set {
            var next = settingsStore.settings
            next.batchASiCPackaging = newValue
            settingsStore.settings = next
        }
    }

    /// Ready, with something to sign, nothing failed and options that can be signed.
    var batchCanStart: Bool {
        batchPhase == .ready
            && batchSettingsSnapshot != nil
            && batchOptionsError == nil
            && batchItems.contains { $0.state == .pending }
            && !batchItems.contains { $0.state == .failed }
    }

    var pdfaMode: PDFAConversionMode {
        get { settingsStore.settings.pdfaMode }
        set {
            var next = settingsStore.settings
            next.pdfaMode = newValue
            settingsStore.settings = next
        }
    }

    init(
        signingProvider: any QualifiedSigningProviding,
        settingsStore: AppSettingsStore,
        recentDocumentStore: RecentDocumentStore
    ) {
        self.signingProvider = signingProvider
        self.settingsStore = settingsStore
        self.recentDocumentStore = recentDocumentStore
        self.mobileSigning = MobileSigningCoordinator(settingsStore: settingsStore)
        let preferences = settingsStore.settings.signingPreferences
        includeQualifiedTimestamp = preferences.qualifiedTimestamp
        includeVisibleSignature = preferences.visibleSignature
        convertToPDFA = preferences.convertToPDFA
        outputFormat = preferences.format.outputFormat
    }

    /// Stores a choice the person made; one the source forces is left out.
    private func rememberPreferences(_ change: (inout AppSettings.SigningPreferences) -> Void) {
        guard !appliesSourceConstraint else { return }
        var preferences = settingsStore.settings.signingPreferences
        change(&preferences)
        guard preferences != settingsStore.settings.signingPreferences else { return }
        var next = settingsStore.settings
        next.signingPreferences = preferences
        settingsStore.settings = next
    }

    /// Changes a choice for the loaded source only, leaving the remembered one alone.
    func applySourceConstraint(_ change: () -> Void) {
        let wasApplying = appliesSourceConstraint
        appliesSourceConstraint = true
        defer { appliesSourceConstraint = wasApplying }
        change()
    }

    /// An unsigned PDF starts from the remembered choices again, also after a signed PDF
    /// or a container forced another format or switched the stamp off.
    private func restoreRememberedChoices() {
        let preferences = settings.signingPreferences
        applySourceConstraint {
            outputFormat = preferences.format.outputFormat
            includeVisibleSignature = preferences.visibleSignature
        }
    }

    private var cardSelectionInUse: Bool {
        isSigning || batchPhase == .preflighting || batchPhase == .signing
    }

    /// The certificate picked by hand in the signing window, remembered for the next time
    /// its card is read.
    func chooseIdentity(_ id: String) {
        guard !cardSelectionInUse else { return }
        selectedIdentityID = id
        rememberPreferences { $0.certificateID = id }
    }

    /// The remembered certificate when the card offers it, else the mandate certificate,
    /// else the first one.
    private func defaultIdentityID(in identities: [SigningIdentityInfo], preferred: String?) -> String? {
        if let preferred, identities.contains(where: { $0.id == preferred }) {
            return preferred
        }
        return identities.first(where: { $0.isMandateCertificate })?.id ?? identities.first?.id
    }

    /// The one answer to "does a mark go into the PDF": the person wants it, chose what it shows
    /// and its place is on the page. A remembered switch without a picture, or with nothing
    /// placed yet (a batch opened right after launch), draws nothing.
    var takesVisualMark: Bool {
        includeVisibleSignature && visualMarkArtwork != nil && visualPlacement != nil
    }

    /// Why the mark cannot go into this PDF. Only the engine adds one without drawing the pages
    /// again, as part of a PAdES signature by card.
    func visualMarkRefusal(viaMobile: Bool) -> String? {
        guard takesVisualMark, !preservesSourceBytes, viaMobile || outputFormat == .attachedASIC else { return nil }
        return visualMarkObstacle?.message
    }

    /// Use the order of this selection, even for files already in the queue.
    func openDocuments(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        guard canOpenDocuments else {
            lastError = "Najprv dokončite alebo zrušte prebiehajúci podpis či dávku."
            return
        }
        let ids = await addDocuments(at: urls, selectLast: false)
        if ids.count == 1, let id = ids.first {
            await selectQueueItem(id)
        } else {
            await prepareBatch(ids: ids)
        }
    }

    /// The person first chooses where a scan from the iPhone stays, then signs that file.
    func importScan(pdfData: Data, saver: ScanSaver = .panels) async {
        guard let file = await saver.save(pdfData, named: ScanSaver.name()) else { return }
        await openDocuments([file])
    }

    /// A document from the shared folder is there already. A signed one goes there from the result screen.
    func canSaveUnsigned(to grant: Data) -> Bool {
        guard step == .prepare, canSignCurrentDocument, sourceSignatureKind == .unsignedPDF, let sourceURL,
              (try? PhoneOutputFolder.resolve(grant)) != nil else { return false }
        return !PhoneOutputFolder.holds(sourceURL, in: grant)
    }

    /// Stores the reviewed bytes, without a stamp or a conversion, and changes nothing about the open document.
    /// Returns the name in the folder.
    func saveUnsigned(to grant: Data) async throws -> String {
        guard canSaveUnsigned(to: grant), let sourceURL else { throw CocoaError(.fileWriteUnknown) }
        let bytes = try Self.reviewedBytes(at: sourceURL, matching: reviewedDigest), name = sourceURL.lastPathComponent
        return try await Task.detached { try DocumentLibrary.add(bytes, filename: name, to: grant) }.value
    }

    var isLoadingDrop = false

    var canOpenDocuments: Bool {
        !isLoadingDrop && !isSigning && !isResolvingCertificate && !isAskingForSigningPIN
            && batchPhase != .preflighting && batchPhase != .ready && batchPhase != .signing
    }

    func loadDocument(at url: URL) async {
        await openDocuments([url])
    }

    @discardableResult
    func addDocuments(at urls: [URL], selectLast: Bool = true) async -> [UUID] {
        lastError = nil
        // Keep the first URL as supplied, including any security scope. Standardize only for matching.
        var unmatched: [URL: Int] = [:]
        var selection: [(url: URL, id: UUID?)] = []
        for url in urls {
            let key = url.standardizedFileURL
            guard unmatched[key] == nil else { continue }
            unmatched[key] = selection.count
            selection.append((url, nil))
        }
        // Scan the existing queue once. Removing each match keeps the first ID and lets us stop early.
        for item in queue {
            if unmatched.isEmpty { break }
            if let index = unmatched.removeValue(forKey: item.url.standardizedFileURL) {
                selection[index].id = item.id
            }
        }
        let ids = selection.map { url, id -> UUID in
            if let id { return id }
            let item = SigningQueueItem(url: url)
            queue.append(item)
            recentDocumentStore.record(url: url)
            return item.id
        }
        if selectLast, let lastID = ids.last { await selectQueueItem(lastID) }
        return ids
    }

    /// A signed output can take a further signature: it joins the queue as its own
    /// document, and its signatures decide the format (`sourceSignatureKind`).
    var canAddFurtherSignature: Bool {
        canOpenDocuments
    }

    func addFurtherSignature(to url: URL) async {
        guard canAddFurtherSignature else { return }
        await loadDocument(at: url)
    }

    /// Adds the clause the SAK register generated; a container that cannot take it safely says why.
    func addAuthorizationClause(from url: URL) {
        guard sourceSignatureKind == .asicContainer, let sourceURL else { return }
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        do {
            let clause = try AuthorizationContainer.Clause(fileName: url.lastPathComponent, data: Data(contentsOf: url))
            // Checked against the container now, so a refusal shows before the card is asked.
            let sourceSecured = sourceURL.startAccessingSecurityScopedResource()
            defer { if sourceSecured { sourceURL.stopAccessingSecurityScopedResource() } }
            _ = try AuthorizationContainer.adding(clause, to: Self.reviewedBytes(at: sourceURL, matching: reviewedDigest))
            authorizationClause = clause
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removeAuthorizationClause() {
        authorizationClause = nil
    }

    /// The PDF the client signed, as the container holds it: the register must generate the
    /// clause for these bytes. A portal may have rewritten the PDF before the client signed.
    func signedPDFsInContainer() -> [AuthorizationContainer.Entry] {
        guard sourceSignatureKind == .asicContainer, let sourceURL else { return [] }
        let secured = sourceURL.startAccessingSecurityScopedResource()
        defer { if secured { sourceURL.stopAccessingSecurityScopedResource() } }
        guard let data = try? Self.reviewedBytes(at: sourceURL, matching: reviewedDigest) else { return [] }
        return (try? AuthorizationContainer.signedPDFs(in: data)) ?? []
    }

    func failImport(_ message: String) {
        guard canOpenDocuments else { return }
        batchItems = []
        batchPhase = .idle
        reset()
        step = .intake
        lastError = message
    }

    func selectQueueItem(_ id: UUID) async {
        guard canOpenDocuments, let item = queue.first(where: { $0.id == id }) else { return }
        batchItems = []
        batchPhase = .idle
        let secured = item.url.startAccessingSecurityScopedResource()
        defer { if secured { item.url.stopAccessingSecurityScopedResource() } }
        guard let bytes = try? Data(contentsOf: item.url),
              let document = previewDocument(for: item.url, data: bytes), document.pageCount > 0 else {
            failImport("Súbor „\(item.displayName)“ sa nepodarilo otvoriť.")
            return
        }
        reviewedDigest = SHA256.hash(data: bytes)
        selectedQueueID = id
        // The previous document's validation must not land while this one is being opened:
        // its own inspection (which issues the next token) comes after analysis and card refresh.
        existingTrees.reset()
        lastError = item.errorMessage
        clearSignatureDetails()
        signedOutputURL = item.signedOutputURL
        outputDirectory = item.signedOutputURL?.deletingLastPathComponent()
        signedPreviewDocument = item.signedOutputURL.flatMap { previewDocument(for: $0) }
        resultTrees.reset()
        self.document = document
        self.sourceURL = item.url
        // The place belongs to the page it was chosen on.
        visualPlacement = nil
        visualPlacementPageCount = nil
        visualMarkObstacle = nil
        sourceSignatureKind = ExistingSignatureGuard.classify(fileName: item.url.lastPathComponent, data: bytes)
        sourceByteCount = bytes.count
        checkContainerForNearby(bytes, name: item.url.lastPathComponent)
        switch sourceSignatureKind {
        case .asicContainer: applySourceConstraint { outputFormat = .attachedASIC }
        // A further PAdES signature sits next to the existing one in the same PDF.
        case .signedPDF: applySourceConstraint { outputFormat = .embeddedPAdES }
        case .unsignedPDF: restoreRememberedChoices()
        }
        if item.status == .signed, item.signedOutputURL != nil {
            step = .done
            if let signed = item.signedOutputURL {
                await resultTrees.load(signed)
            }
            return
        }
        step = .prepare
        isAnalyzing = true
        let doc = UncheckedSendable(document)
        let generation = documentGeneration
        let (currentAnalysis, obstacle) = await Task.detached(priority: .userInitiated) {
            (PDFAnalysisEngine().analyze(document: doc.value), VisualMarkObstacle.inspect(doc.value))
        }.value
        guard generation == documentGeneration else { return }
        analysis = currentAnalysis
        visualMarkObstacle = obstacle
        signaturePage = max(analysis.totalPages - 1, 0)
        isAnalyzing = false
        await refreshIdentities()
        await inspectExistingSignatures()
    }

    private func checkContainerForNearby(_ bytes: Data, name: String) {
        containerVerdict = nil
        containerCheck = nil
        guard sourceSignatureKind == .asicContainer else { return }
        guard NearbySession.isContainer(name) else { containerVerdict = .refused(.other); return }
        let generation = documentGeneration
        containerCheck = Task {
            let refusal = await checkContainer(bytes)
            // The answer belongs to the document it was asked for.
            guard generation == documentGeneration else { return }
            containerVerdict = refusal.map(ContainerVerdict.refused) ?? .allowed
        }
    }

    func removeQueueItem(_ id: UUID) {
        guard canOpenDocuments else { return }
        queue.removeAll { $0.id == id }
        if selectedQueueID == id {
            selectedQueueID = nil
            document = nil
            sourceURL = nil
            existingTrees.reset()
            if queue.isEmpty {
                step = .intake
            }
        }
    }

    func inspectExistingSignatures() async {
        guard let sourceURL else {
            existingTrees.reset()
            return
        }
        await existingTrees.load(sourceURL)
    }

    func revalidateExistingSignatures() async {
        guard let sourceURL, existingSignatureState.phase != .inspecting else { return }
        await existingTrees.revalidate(sourceURL)
    }

    func revalidateResultSignatures() async {
        guard let signedOutputURL, resultSignatureState.phase != .inspecting else { return }
        await resultTrees.revalidate(signedOutputURL)
    }

    private func resetSignatureTrees() {
        existingTrees.reset()
        resultTrees.reset()
    }

    private var isRefreshingIdentities = false
    private(set) var isResolvingCertificate = false
    var certificateLoadError: String?
    private var lastCertificateLoadPIN: String?

    var signingProviderIsDemo: Bool {
        signingProvider is DemoSigningProvider
    }

    static let containerNeedsCardMessage =
        "Do existujúceho kontajnera ASiC-E sa podpis cez QR kód pridať nedá. Podpíšte ho kartou."
    static let containerNeedsEngineMessage =
        "Pridať podpis do existujúceho kontajnera ASiC-E vie iba podpisový engine s kartou."
    static let containerInBatchMessage =
        "Kontajner ASiC-E sa v dávke podpísať nedá. Otvorte ho samostatne a pridajte podpis."

    var hasResolvedCertificate: Bool {
        signingProviderIsDemo || identities.contains {
            $0.id == selectedIdentityID && $0.id.hasPrefix(EngineBridgeSigningProvider.certificateIdentityPrefix)
        }
    }

    /// Certifikát musí byť známy pred vykreslením vizuálneho podpisu.
    /// An eID reads its certificates with an empty PIN: the engine asks the eID client
    /// for the BOK in its own window.
    func resolveCertificateForPreview(force: Bool = false) async {
        guard !externalSigningIsBusy(), !cardSelectionInUse else { return }
        guard force || !hasResolvedCertificate else { return }
        guard force || lastCertificateLoadPIN != signingPIN else { return }
        let requestedID = batchPhase == .ready ? batchSettingsSnapshot?.selectedIdentityID : selectedIdentityID
        _ = await resolveCertificate(pin: signingPIN, requestedID: requestedID)
    }

    /// Only signing itself may initiate a certificate read while its request is in flight.
    private func resolveCertificate(pin: String, requestedID: String?) async -> String? {
        let handsKeyboardToEID = asksEIDForBOK(requestedID)
        guard !signingProviderIsDemo, !pin.isEmpty || handsKeyboardToEID,
              !isResolvingCertificate else { return nil }
        let preferred = settings.signingPreferences.certificateID
        let previousSelection = selectedIdentityID
        isResolvingCertificate = true
        lastCertificateLoadPIN = pin
        defer { isResolvingCertificate = false }

        let resolved = await middlewareInput.during(handsKeyboardToEID) {
            await signingProvider.resolveIdentities(pin: pin)
        }
        guard !Task.isCancelled,
              isSigning || (signingPIN == pin && selectedIdentityID == previousSelection) else { return nil }
        guard let resolved, !resolved.isEmpty else {
            certificateLoadError = (signingProvider as? EngineBridgeSigningProvider)?.lastResolveError
                ?? "Načítanie certifikátu zlyhalo."
            return nil
        }
        identities = resolved
        if let requestedID, requestedID.hasPrefix(EngineBridgeSigningProvider.certificateIdentityPrefix) {
            // A concrete serial is binding even if discovery now lists a different default.
            guard resolved.contains(where: { $0.id == requestedID }) else {
                selectedIdentityID = nil
                let message = "Vybraný certifikát sa na karte nenašiel. Skontrolujte kartu a výber certifikátu."
                certificateLoadError = message
                if batchPhase == .ready { finishBatchPreflight(blockingErrors: [message]) }
                return nil
            }
            selectedIdentityID = requestedID
        } else {
            selectedIdentityID = defaultIdentityID(in: resolved, preferred: preferred)
        }
        certificateLoadError = nil
        return selectedIdentityID
    }

    func refreshIdentities() async {
        guard !externalSigningIsBusy() else { return }
        guard !cardSelectionInUse, !isRefreshingIdentities else { return }
        isRefreshingIdentities = true
        defer { isRefreshingIdentities = false }
        applyReaderIdentities(await signingProvider.availableIdentities())
    }

    /// Takes what the reader reports: from `refreshIdentities` or from the shared
    /// `CardReaderStatus` poll, so the store never polls the reader on its own.
    func applyReaderIdentities(_ discovered: [SigningIdentityInfo]) {
        guard !cardSelectionInUse else { return }
        if identities != discovered { identities = discovered }
        // Karta vybratá → vynúť nové overenie PIN (každá karta má iný PIN).
        if identities.isEmpty {
            if !signingPIN.isEmpty { signingPIN = "" }
            certificateLoadError = nil
            lastCertificateLoadPIN = nil
            selectedIdentityID = nil
            return
        }
        if selectedIdentityID == nil || !identities.contains(where: { $0.id == selectedIdentityID }) {
            selectedIdentityID = defaultIdentityID(in: identities, preferred: settings.signingPreferences.certificateID)
        }
    }

    var externalSigningIsBusy: @MainActor () -> Bool = { false }

    var unconfirmedDocumentID: UUID? {
        guard let id = selectedQueueID, queue.first(where: { $0.id == id })?.status == .unconfirmed else { return nil }
        return id
    }

    /// Acknowledging a check never submits a request. Signing still takes a separate action.
    func confirmSignatureReview(for id: UUID) {
        guard canOpenDocuments, batchItems.isEmpty, id == selectedQueueID,
              let index = queue.firstIndex(where: { $0.id == id && $0.status == .unconfirmed }) else { return }
        queue[index].status = .ready
        queue[index].errorMessage = nil
        lastError = nil
    }

    private var canSignCurrentDocument: Bool {
        canOpenDocuments && batchItems.isEmpty && document != nil && !externalSigningIsBusy()
            && unconfirmedDocumentID == nil
    }

    var canSign: Bool {
        canSignCurrentDocument && selectedIdentityID != nil
    }

    /// Mobile signing always uses the qualified certificate on the eID, which is known only
    /// after the phone signs, so the baked stamp describes the channel instead of the card.
    static let mobileStampCertificateName = "Občiansky preukaz (eID) cez Autogram v mobile"
    static let qualifiedSignatureLabel = "Kvalifikovaný elektronický podpis"
    static let eidentitaSignatureLabel = "Podpis z eIdentity"
    static let eidentitaStampCertificateName = "Občiansky preukaz (eID) cez eIdentitu"
    func stampCertificateName(viaMobile: Bool, mobileMethod: MobileSigningMethod = .autogramMobile) -> String? {
        if viaMobile {
            if mobileMethod.usesChevron7 { return "Občiansky preukaz (eID) cez Chevron7" }
            return mobileMethod == .eidentita ? Self.eidentitaStampCertificateName : Self.mobileStampCertificateName
        }
        return identities.first(where: { $0.id == selectedIdentityID })?.label
    }

    func stampQualification(viaMobile: Bool) -> String? {
        if viaMobile { return Self.qualifiedSignatureLabel }
        return identities.first(where: { $0.id == selectedIdentityID })?.isQualified == true
            ? Self.qualifiedSignatureLabel : nil
    }

    /// Whether a signature gets a qualified timestamp: the switch, as in upstream Autogram.
    /// Extending an existing container always timestamps (the engine extends it at Baseline T),
    /// and a provider that cannot sign without one forces it for the card.
    func addsQualifiedTimestamp(viaMobile: Bool) -> Bool {
        includeQualifiedTimestamp
            || (!viaMobile && (signingProvider.alwaysAddsQualifiedTimestamp || sourceSignatureKind == .asicContainer))
    }

    /// Only a provider that adds one, and only to a new signature: an existing container is
    /// extended and keeps its own data.
    var contentTimestampIsAvailable: Bool {
        signingProvider.addsContentTimestamp && sourceSignatureKind != .asicContainer
    }

    /// A signature with QTS gets both timestamps: one inside the signed data before signing (the
    /// time after which it was signed) and the signature timestamp after it. The phone services
    /// build their own signature, so a phone signature carries only theirs.
    func addsContentTimestamp(viaMobile: Bool) -> Bool {
        includeQualifiedTimestamp && !viaMobile && contentTimestampIsAvailable
    }

    static let contentTimestampNote = "Pri podpise kartou pridá aj časovú pečiatku údajov pred podpisom, ako ju vyžaduje úradne osvedčený podpis (§ 23 ods. 1 písm. b) zákona o e-Governmente)."

    /// The note under the QTS switch, only where the card adds the timestamp inside the data.
    var qualifiedTimestampContentNote: String? {
        contentTimestampIsAvailable && qualifiedTimestampSwitchIsOn ? Self.contentTimestampNote : nil
    }

    var showsTimestampAuthorityPicker: Bool {
        qualifiedTimestampSwitchIsOn || signingProvider.alwaysAddsQualifiedTimestamp
    }

    static let mobileTimestampAuthorityLabel = "služba podpisu mobilom"

    /// The authority a visible stamp names. The phone services pick their own timestamp
    /// authority, so the Settings choice would be a false claim on that path.
    func stampTimestampAuthorityName(viaMobile: Bool, timestamped: Bool) -> String? {
        guard timestamped else { return nil }
        return viaMobile ? Self.mobileTimestampAuthorityLabel : timestampAuthority(for: outputFormat).name
    }

    /// The switch shows on and locked when the card must timestamp and nothing else can sign.
    var qualifiedTimestampIsLocked: Bool {
        sourceSignatureKind == .asicContainer
            || (signingProvider.alwaysAddsQualifiedTimestamp && !isMobileSigningAvailable)
    }

    /// The last verdict for the authority chosen now, as a note under the picker.
    var selectedAuthorityQualificationNote: (text: String, isWarning: Bool)? {
        guard let verdict = timestampQualificationByAuthority[signatureTSAURL] else { return nil }
        return ("Naposledy: \(verdict.slovakDescription)", verdict != .qualified)
    }

    var qualifiedTimestampSwitchIsOn: Bool {
        get { includeQualifiedTimestamp || qualifiedTimestampIsLocked }
        set { includeQualifiedTimestamp = newValue }
    }

    /// Shown under the timestamp pickers while a custom authority of unknown qualification is chosen.
    var timestampAuthorityWarning: String? {
        settings.activeTSAQualificationIsUnverified ? TimestampAuthority.unverifiedQualificationWarning : nil
    }

    static let cardAlwaysTimestampsNote = "Podpis kartou vždy obsahuje kvalifikovanú časovú pečiatku."
    static let containerAlwaysTimestampsNote = "Pridanie podpisu do existujúceho kontajnera vždy obsahuje časovú pečiatku."

    var qualifiedTimestampNote: String? {
        if sourceSignatureKind == .asicContainer { return Self.containerAlwaysTimestampsNote }
        guard signingProvider.alwaysAddsQualifiedTimestamp else { return nil }
        if qualifiedTimestampIsLocked { return Self.cardAlwaysTimestampsNote }
        return includeQualifiedTimestamp ? nil : "Vypnutie platí len pre Autogram v mobile a eIdentitu. \(Self.cardAlwaysTimestampsNote)"
    }

    var isMobileSigningAvailable: Bool {
        settings.mobileSigningEnabled && !signingProviderIsDemo
    }

    var canSignViaMobile: Bool {
        canSignCurrentDocument && isMobileSigningAvailable
            && sourceSignatureKind != .asicContainer
            // The phone path can only bake a stamp into the PDF, which a signed PDF refuses.
            && !(preservesSourceBytes && takesVisualMark)
    }

    /// The iPhone signs the reviewed bytes as they are, without the Mac's stamp, so a stamp
    /// chosen for the card does not stand in the way. A container waits for the check of the iPhone's rules.
    var canSignNearby: Bool {
        canSignCurrentDocument && nearbyTakesSource
            && (sourceSignatureKind != .asicContainer || containerVerdict == .allowed)
    }

    /// Another person's iPhone takes only a PDF.
    var canSignRemotely: Bool {
        canSignCurrentDocument && nearbyTakesSource && sourceSignatureKind != .asicContainer
    }

    private var nearbyTakesSource: Bool {
        isMobileSigningAvailable && nearbyRefusal == nil
            && (1...NearbyVerification.maximumSourceBytes).contains(sourceByteCount)
    }

    /// Why this container cannot go to the iPhone. The phone signs the file as it is, so a clause chosen here would be lost.
    var nearbyRefusal: String? {
        guard isMobileSigningAvailable, sourceSignatureKind == .asicContainer else { return nil }
        if authorizationClause != nil { return "Cez iPhone sa podpísať nedá: doložku a podpis pridáte spolu iba kartou." }
        guard case .refused(let refusal) = containerVerdict else { return nil }
        return refusal.text
    }

    /// The user's own iPhone comes before the QR apps whenever it can take the document: no QR
    /// code and no upload to a server. Nil leaves the choice to the menu of the other apps.
    func preferredMobileMethod(nearbyAvailable: Bool) -> MobileSigningMethod? {
        nearbyAvailable && nearbyTakesSource ? .chevron7 : nil
    }

    /// The iPhone's per-request profile must not change the next document's format.
    func resultFormat(for method: MobileSigningMethod?) -> SigningOutputFormat {
        guard method?.usesChevron7 == true else { return outputFormat }
        return sourceSignatureKind == .asicContainer ? .attachedASIC : .embeddedPAdES
    }

    /// Portal client for eIdentita signing, minted from the Keychain key and the
    /// user id in settings. Missing pieces are a settings error, not a transport one.
    private func eidentitaClient() throws -> AGPClient {
        try AGPClient.configured(userID: settingsStore.settings.agpUserID,
                                 baseURL: settingsStore.settings.agpBaseURLValue,
                                 keyStore: agpKeyStore)
    }

    /// Whether the engine asks the eID client for the BOK, in its own window, for this identity.
    /// The flag belongs to the card's driver, so when the reader poll replaced the
    /// certificates with the card's placeholder (during a batch), that row decides.
    private func asksEIDForBOK(_ identityID: String?) -> Bool {
        EIDKeyboardHandoff.applies(to: identities.first { $0.id == identityID } ?? identities.first)
    }

    /// The selected card takes its BOK in the eID client's window, so nothing waits for a PIN here.
    var selectedCardAsksForBOK: Bool {
        asksEIDForBOK(selectedIdentityID)
    }

    /// Whether the batch card shows its PIN row and refuses to start without a PIN:
    /// a card that takes its PIN from the app, or (outside Demo) no card known yet or a
    /// visible stamp, whose signer name needs the certificates, unless an eID reads them.
    var batchNeedsPIN: Bool {
        if identities.first(where: { $0.id == selectedIdentityID })?.requiresPIN == true { return true }
        guard !signingProviderIsDemo else { return false }
        if identities.isEmpty { return true }
        return batchSettingsSnapshot?.includeVisibleSignature == true && !selectedCardAsksForBOK
    }

    /// The selected card takes its PIN from the app (not the eID's BOK window) and none is entered.
    /// The engine reports `requiresPIN` false for an eID (`usesProtectedAuthenticationPath`).
    var signingNeedsPIN: Bool {
        guard let selected = identities.first(where: { $0.id == selectedIdentityID }) else { return false }
        return selected.requiresPIN && signingPIN.isEmpty
    }

    func sign(viaMobile: Bool = false, mobileMethod: MobileSigningMethod = .autogramMobile,
              phone: (any PhoneSigning)? = nil) async {
        guard !externalSigningIsBusy() else { lastError = "Chevron7 už spracúva inú požiadavku na podpis."; return }
        guard canSignCurrentDocument, let document, let inputURL = sourceURL else { return }
        guard phone.map({ $0.method == mobileMethod }) ?? !mobileMethod.usesChevron7 else { return }
        let generation = documentGeneration
        let expectedDigest = reviewedDigest
        if let phone {
            guard viaMobile, mobileMethod == .chevron7 ? canSignNearby : canSignRemotely, expectedDigest != nil,
                  !phone.started, !phone.cancelled, phone.isAvailable else {
                lastError = nearbyRefusal
                    ?? "Na iPhone možno poslať iba jeden dokument do 32 MB: PDF bez formulárov a aktívneho obsahu alebo podpísaný .asice."
                return
            }
        }
        if phone == nil, let refusal = visualMarkRefusal(viaMobile: viaMobile) {
            lastError = refusal
            return
        }
        // Ask for the PIN instead of failing with "Certifikát nie je dostupný".
        if !viaMobile, signingNeedsPIN {
            lastError = nil
            isAskingForSigningPIN = true
            return
        }
        if sourceSignatureKind == .asicContainer { applySourceConstraint { outputFormat = .attachedASIC } }
        // The panel switches this off too; a stamp that cannot be drawn must not
        // make signing wait for the card's certificate.
        if bakedVisualStampIsBlocked { applySourceConstraint { includeVisibleSignature = false } }
        lastError = nil
        isSigning = true
        isSigningViaMobile = viaMobile
        let timestamped = phone != nil || addsQualifiedTimestamp(viaMobile: viaMobile)
        let contentTimestamped = addsContentTimestamp(viaMobile: viaMobile)
        lastSignatureTimestamped = timestamped
        lastSignatureContentTimestamped = contentTimestamped
        lastMobileSigningMethod = viaMobile ? mobileMethod : nil
        clientMissedReceipt = false
        lastTimestampQualification = nil
        // Keep the confirmed settings through certificate resolution, stamping, signing and saving.
        // In particular, an ASiC-E result's PDF is the input, not a signed PAdES output.
        let format = resultFormat(for: lastMobileSigningMethod)
        let authority = timestampAuthority(for: format)
        let authorityURL = authority.url
        lastTimestampAuthority = viaMobile ? nil : authority
        let stampAuthority = stampTimestampAuthorityName(viaMobile: viaMobile, timestamped: timestamped)
        let preparePDFA = convertToPDFA
        let conversionMode = pdfaMode
        let markArtwork = takesVisualMark ? visualMarkArtwork : nil
        let includeStamp = markArtwork != nil
        let placement = visualPlacement
        let stampPage = placement?.pageIndex ?? min(signaturePage, analysis.totalPages - 1)
        let stampRect = signatureRect
        let stampLayout = visualSignatureLayout
        let pin = viaMobile || signingPIN.isEmpty ? nil : signingPIN
        let requestedIdentityID = selectedIdentityID
        let authorization = sourceSignatureKind == .asicContainer ? authorizationClause : nil
        statusText = phone != nil ? (mobileMethod == .chevron7 ? "Čakám na iPhone…" : "Čakám na klienta…") :
            (includeStamp ? "Pripravujem vizuálny podpis…" : "Podpisujem…")

        do {
            var signingIdentityID = requestedIdentityID
            if !viaMobile, includeStamp, !signingProviderIsDemo, !hasResolvedCertificate {
                statusText = "Načítavam certifikát pre vizuálny podpis…"
                signingIdentityID = await resolveCertificate(pin: pin ?? "", requestedID: requestedIdentityID)
                try Task.checkCancellation()
                guard signingIdentityID != nil, hasResolvedCertificate else {
                    throw SigningError.signingFailed(
                        certificateLoadError ?? "Pred vizuálnym podpisom sa nepodarilo načítať certifikát.")
                }
            }
            let signingIdentity = viaMobile ? nil : identities.first { $0.id == signingIdentityID }
            let handsKeyboardToEID = asksEIDForBOK(signingIdentityID)
            let secured = inputURL.startAccessingSecurityScopedResource()
            defer { if secured { inputURL.stopAccessingSecurityScopedResource() } }
            var pdfData = try Self.reviewedBytes(at: inputURL, matching: expectedDigest)
            let originalPdfData = pdfData
            pdfaPrepared = false
            pdfaAfterSign = false
            // A document that already carries a signature is signed exactly as it is:
            // every rewrite below goes through PDFKit and would drop that signature.
            let sourceKind = ExistingSignatureGuard.classify(
                fileName: inputURL.lastPathComponent, data: pdfData)
            // The iPhone sheets confirm their own per-operation profile. Never rewrite its input.
            let preservesSourceBytes = sourceKind != .unsignedPDF || phone != nil
            if sourceKind == .asicContainer {
                guard !viaMobile || mobileMethod == .chevron7 else {
                    throw SigningError.signingFailed(Self.containerNeedsCardMessage)
                }
                guard viaMobile || signingProvider.addsSignatureToExistingContainer else {
                    throw SigningError.signingFailed(Self.containerNeedsEngineMessage)
                }
            }
            // The clause joins the container here, after the client's bytes were checked
            // against the reviewed ones; the PDF/A and stamp steps below never touch a container.
            if let authorization {
                pdfData = try AuthorizationContainer.adding(authorization, to: pdfData)
            }
            let authorizationRepack = authorization == nil ? nil : pdfData
            var visualStampWasPreapplied = false
            // The card path lets the Java engine draw the PAdES appearance; the AVM server
            // cannot, so signing with mobile bakes the stamp into the PDF like the ASiC-E path.
            let preappliesVisualStamp = !preservesSourceBytes
                && (format == .attachedASIC || viaMobile)
            if let markArtwork, preappliesVisualStamp {
                let stamp = VisibleSignatureStamper.StampData(
                    fullName: displayName(),
                    timestamp: Date(),
                    pageIndex: stampPage,
                    normalizedRect: stampRect,
                    artwork: markArtwork,
                    rotationDegrees: placement?.rotationDegrees ?? 0,
                    certificateName: stampCertificateName(viaMobile: viaMobile, mobileMethod: mobileMethod),
                    certificateQualification: stampQualification(viaMobile: viaMobile),
                    timestampAuthorityName: stampAuthority,
                    layout: stampLayout)
                pdfData = try await Self.stampPDFData(
                    pdfData, stamp: stamp, includeTimestamp: timestamped, stamper: stamper)
                visualStampWasPreapplied = true
            }

            if preparePDFA, !preservesSourceBytes, !pdfData.isEmpty {
                statusText = "Konvertujem do PDF/A…"
                let title = inputURL.deletingPathExtension().lastPathComponent
                // PAdES DSS rozbije vektorový incremental PDF/A: raster je jediný spoľahlivý vstup.
                let mode: PDFAConversionMode =
                    format == .embeddedPAdES || visualStampWasPreapplied
                    ? .rasterGuaranteed
                    : conversionMode
                let pdfaDocument = PDFDocument(data: pdfData) ?? document
                pdfData = try PDFAConverter().convert(document: pdfaDocument, mode: mode, title: title)
                var pdfaCheck = PDFAValidator().validate(pdfData)
                if !pdfaCheck.isValid {
                    pdfData = try PDFAConverter().convert(
                        document: PDFDocument(data: pdfData) ?? pdfaDocument,
                        mode: .rasterGuaranteed,
                        title: title)
                    pdfaCheck = PDFAValidator().validate(pdfData)
                }
                guard pdfaCheck.isValid else {
                    throw SigningError.signingFailed(
                        "Konverzia do PDF/A zlyhala: \(pdfaCheck.issues.joined(separator: "; ")).")
                }
                pdfaPrepared = true
                statusText = "PDF/A je pripravené, podpisujem…"
            }

            statusText = viaMobile ? "Čakám na podpis z mobilu…" : "Podpisujem kvalifikovaným podpisom…"
            let pdfName = inputURL.lastPathComponent
            let visualStamp: VisualStampSpec?
            if phone == nil, let markArtwork, format == .embeddedPAdES {
                visualStamp = VisualStampSpec(
                    fullName: displayName(),
                    timestamp: Date(),
                    pageIndex: stampPage,
                    normalizedRect: pdfaPrepared
                        ? Self.markRect(stampRect, on: document, page: stampPage, movedTo: pdfData) : stampRect,
                    artwork: markArtwork,
                    // Po PDF/A rasteri sú iné rozmery strany: vždy mapovať z normalizovaného rectu na aktuálne PDF.
                    pdfPageRect: pdfaPrepared ? nil : placement?.pageRect,
                    rotationDegrees: placement?.rotationDegrees ?? 0,
                    qualification: signingIdentity?.isQualified == true
                        ? "Kvalifikovaný elektronický podpis" : nil,
                    certificateName: signingIdentity?.label,
                    timestampAuthorityName: stampAuthority,
                    layout: stampLayout)
            } else {
                visualStamp = nil
            }
            try Task.checkCancellation()
            let signed: SignedConversionResult
            if viaMobile {
                switch mobileMethod {
                case .chevron7, .chevron7Client:
                    guard let phone, pdfData == originalPdfData else { throw CancellationError() }
                    signed = try await phone.sign(name: pdfName, pdf: originalPdfData)
                    guard sourceURL == inputURL, generation == documentGeneration, reviewedDigest == expectedDigest,
                          try Self.reviewedBytes(at: inputURL, matching: expectedDigest) == originalPdfData else {
                        throw SigningError.signingFailed("Pôvodný dokument sa zmenil.")
                    }
                case .autogramMobile:
                    // The phone signs on the AVM server; only the final step differs from the card path.
                    let level: AVMSignatureLevel = format == .embeddedPAdES
                        ? .pades(timestamp: timestamped)
                        : .xades(timestamp: timestamped)
                    let upload = AVMUploadRequest(filename: pdfName,
                                                  data: pdfData,
                                                  mimeType: AVMUploadRequest.pdfMimeType,
                                                  level: level,
                                                  container: format == .attachedASIC ? .asicE : nil)
                    let document = try await mobileSigning.sign(upload)
                    signed = try AVMResultMapper.conversionResult(from: document,
                                                                  outputFormat: format,
                                                                  uploadedPDF: pdfData)
                case .eidentita:
                    // The phone signs on the portal; the QR comes from its eIdentita session page.
                    let request = AGPSigningRequest(filename: pdfName,
                                                    data: pdfData,
                                                    mimeType: AVMUploadRequest.pdfMimeType,
                                                    format: format == .embeddedPAdES ? .pades : .xades,
                                                    level: timestamped ? .baselineT : .baselineB)
                    let file = try await mobileSigning.signViaEidentita(request, client: eidentitaClient())
                    // The portal validates the upload, so a returned file is a qualified signature.
                    // No mandate check here: this is ordinary mobile signing, ZaKo keeps its own.
                    switch format {
                    case .embeddedPAdES:
                        signed = SignedConversionResult(pdfData: file.data, asicData: nil, signedAt: Date(),
                                                        signatureLabel: Self.eidentitaSignatureLabel,
                                                        isLegallyBinding: true)
                    case .attachedASIC:
                        signed = SignedConversionResult(pdfData: pdfData, asicData: file.data, signedAt: Date(),
                                                        signatureLabel: Self.eidentitaSignatureLabel,
                                                        isLegallyBinding: true)
                    }
                }
            } else {
                guard let identityID = signingIdentityID else {
                    throw SigningError.identityUnavailable
                }
                let request = SigningRequest(
                    pdfData: pdfData,
                    identityID: identityID,
                    includeTimestamp: timestamped,
                    tsaURL: timestamped || contentTimestamped ? authorityURL : nil,
                    outputFormat: format,
                    pin: pin,
                    extraFiles: [ASiCEPackager.Entry(path: pdfName, data: pdfData)],
                    visualStamp: visualStamp,
                    filename: pdfName,
                    // The engine builds the ASiC-E around the document itself.
                    signsExtraFilesAsDataObjects: true,
                    includeContentTimestamp: contentTimestamped)
                // A failed call may already have reached the card. Only the person can start another.
                signed = try await middlewareInput.during(handsKeyboardToEID) {
                    try await signingProvider.sign(request)
                }
            }

            lastTimestampQualification = signed.timestampQualification
            if !viaMobile, timestamped, let verdict = signed.timestampQualification {
                timestampQualificationByAuthority[authorityURL] = verdict
            }
            if let authorization, let authorizationRepack {
                guard let container = signed.asicData else {
                    throw SigningError.signingFailed("Podpisová služba nevytvorila kontajner ASiC-E.")
                }
                try AuthorizationContainer.verifySigned(container, from: authorizationRepack, clause: authorization)
                // Čl. 8 písm. b) asks for a qualified timestamp; an unverified one is shown on the done screen.
                if signed.timestampQualification == .notQualified {
                    throw AuthorizationContainer.Failure.timestampNotQualified
                }
            }
            statusText = "Ukladám…"
            let saved = try saveOutput(
                signed, for: inputURL, format: format,
                stem: authorization == nil ? nil : inputURL.deletingPathExtension().lastPathComponent + "_autorizovane")
            phone?.didSave()
            clientMissedReceipt = phone?.missedReceipt == true
            // Demo can also return a companion container for a PDF.
            if format == .embeddedPAdES, signed.asicData != nil {
                _ = try saveOutput(signed, for: inputURL, format: .attachedASIC)
            }
            outputDirectory = saved.deletingLastPathComponent()
            signedOutputURL = saved
            signedDocumentStore?.record(
                displayName: signedOutputURL?.lastPathComponent ?? pdfName,
                origin: .app,
                method: viaMobile ? .mobile : .card,
                signatureLevel: format == .embeddedPAdES
                    ? (timestamped ? "PAdES_BASELINE_T" : "PAdES_BASELINE_B")
                    : (timestamped ? "XAdES_BASELINE_T" : "XAdES_BASELINE_B"),
                signedBy: signed.signatureLabel,
                url: signedOutputURL)
            if let index = queue.firstIndex(where: { $0.id == selectedQueueID }) {
                queue[index].status = .signed
                queue[index].signedOutputURL = signedOutputURL
                queue[index].errorMessage = nil
            }
            if let signedURL = signedOutputURL {
                signedPreviewDocument = PDFDocument(data: signed.pdfData)
                    ?? previewDocument(for: signedURL)
                await resultTrees.load(signedURL)
                pdfaAfterSign = PDFAValidator().validate(signed.pdfData).isValid
                    || (signed.asicData != nil && pdfaPrepared)
            }

            resultIdentity = signingIdentity
            if sourceKind == .asicContainer {
                lastVisualMark = nil
            } else if visualStampWasPreapplied || (visualStamp != nil && !signingProviderIsDemo) {
                lastVisualMark = .page(stampPage + 1)
            } else {
                lastVisualMark = visualStamp == nil ? .absent : .demo
            }
            result = signed
            statusText = ""
            step = .done
        } catch {
            statusText = ""
            let userCancelled = phone.map { $0.cancelled || error is CancellationError } ?? false
            let checkPhone = phone?.releasedDocument == true
            phone?.cancel()
            let reason = userCancelled ? "Prenos sa skončil." : error.localizedDescription
            let detail = checkPhone
                ? reason.replacingOccurrences(of: " Podpis neopakujte.", with: "") + " " + (phone?.advice ?? "")
                : error.localizedDescription
            let wasCancelled = (error as? AVMError) == .cancelled || (error as? AGPError) == .cancelled
                || (userCancelled && !checkPhone)
            if wasCancelled {
                // Explicit provider cancellation or a transfer to an iPhone stopped before PDF release.
                if let index = queue.firstIndex(where: { $0.id == selectedQueueID }),
                   queue[index].status == .signing {
                    queue[index].status = .ready
                }
            } else {
                lastError = detail
                if let index = queue.firstIndex(where: { $0.id == selectedQueueID }) {
                    queue[index].status = (error as? SigningError) == .signatureOutcomeUnknown ? .unconfirmed : .failed
                    queue[index].errorMessage = detail
                }
            }
        }
        isSigning = false
        isSigningViaMobile = false
    }

    var unsignedQueueItems: [SigningQueueItem] {
        queue.filter { $0.status == .ready || $0.status == .failed }
    }

    /// Match firstIndex semantics. Each map is valid only for the current synchronous pass.
    private static func firstPositions<Item: Identifiable>(in items: [Item]) -> [Item.ID: Int] {
        Dictionary(items.indices.lazy.map { (items[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func prepareBatch(ids: [UUID]) async {
        guard !externalSigningIsBusy() else { return }
        guard !isLoadingDrop, !cardSelectionInUse, !isResolvingCertificate else { return }
        let requestedIdentityID = selectedIdentityID
        let preferredIdentityID = settings.signingPreferences.certificateID
        let pin = signingPIN
        invalidateBatchWork()
        let generation = batchGeneration
        batchPhase = .preflighting
        batchItems = []
        batchCompletedCount = 0
        batchFailedCount = 0
        batchCurrentIndex = nil
        batchErrorDecisionRequest = nil
        batchSettingsSnapshot = nil
        batchOptionsError = nil
        batchPIN = nil
        lastError = nil

        var seenURLs = Set<URL>()
        var selectedItems: [SigningQueueItem] = []
        var inputErrors: [String] = []
        let queuePositions = ids.count > 1 ? Self.firstPositions(in: queue) : [:]
        for id in ids {
            let position = ids.count == 1 ? queue.firstIndex { $0.id == id } : queuePositions[id]
            guard let position else {
                inputErrors.append("Dokument s identifikátorom \(id.uuidString) sa nenachádza vo fronte.")
                continue
            }
            let item = queue[position]
            guard item.status == .ready || item.status == .failed else {
                inputErrors.append(item.status == .unconfirmed
                    ? "Otvorte dokument „\(item.displayName)“ samostatne a najprv overte výsledok podpisu."
                    : "Dokument \(item.displayName) nie je pripravený na podpis.")
                continue
            }
            let standardizedURL = item.url.standardizedFileURL
            guard seenURLs.insert(standardizedURL).inserted else { continue }
            selectedItems.append(item)
        }

        guard !selectedItems.isEmpty, inputErrors.isEmpty else {
            if selectedItems.isEmpty, inputErrors.isEmpty {
                inputErrors.append("Na podpisovanie nebol vybraný žiadny dokument.")
            }
            batchItems = selectedItems.map {
                BatchItem(id: $0.id, displayName: $0.displayName, url: $0.url,
                          state: .failed, errorMessage: inputErrors.first)
            }
            batchFailedCount = batchItems.count
            batchPhase = .idle
            lastError = inputErrors.joined(separator: " ")
            return
        }

        batchItems = selectedItems.map {
            BatchItem(id: $0.id, displayName: $0.displayName, url: $0.url)
        }

        var blockingErrors: [String] = inputErrors
        guard batchGeneration == generation else { return }
        var documents: [UUID: PDFDocument] = [:]
        for index in batchItems.indices {
            let item = batchItems[index]
            let secured = item.url.startAccessingSecurityScopedResource()
            defer { if secured { item.url.stopAccessingSecurityScopedResource() } }
            if ExistingSignatureGuard.hasContainerExtension(item.url.lastPathComponent) {
                batchItems[index].state = .failed
                batchItems[index].errorMessage = Self.containerInBatchMessage
                continue
            }
            guard item.url.isFileURL, let data = try? Data(contentsOf: item.url),
                  let document = PDFDocument(data: data), document.pageCount > 0 else {
                batchItems[index].state = .failed
                batchItems[index].errorMessage = "Dokument \(item.displayName) sa nepodarilo načítať ako PDF."
                continue
            }
            batchItems[index].reviewedDigest = SHA256.hash(data: data)
            batchItems[index].isSignedPDF = ExistingSignatureGuard.pdfContainsSignature(data)
            batchItems[index].stampObstacle = batchItems[index].isSignedPDF
                ? nil : VisualMarkObstacle.inspect(document)?.message
            documents[item.id] = document
        }

        if documents.isEmpty {
            let messages = batchItems.compactMap(\.errorMessage)
            batchFailedCount = batchItems.count
            batchPhase = .idle
            lastError = messages.joined(separator: " ")
            return
        }

        let discovered = await signingProvider.availableIdentities()
        guard batchGeneration == generation else { return }
        identities = discovered
        selectedIdentityID = requestedIdentityID ?? defaultIdentityID(in: discovered, preferred: preferredIdentityID)
        guard batchGeneration == generation else { return }
        guard let discoveredIdentityID = selectedIdentityID,
              var identity = discovered.first(where: { $0.id == discoveredIdentityID }) else {
            blockingErrors.append("Nie je dostupný podpisový certifikát.")
            finishBatchPreflight(blockingErrors: blockingErrors)
            return
        }
        guard identity.hasPrivateKey else {
            blockingErrors.append("Vybraný certifikát nemá dostupný súkromný kľúč.")
            finishBatchPreflight(blockingErrors: blockingErrors)
            return
        }

        let inspectableItems = selectedItems.filter { documents[$0.id] != nil }
        let inspections = await signingProvider.inspectInputSignatures(
            in: inspectableItems.map(\.url))
        guard batchGeneration == generation else { return }
        let inspectionPositions = Self.firstPositions(in: batchItems)
        for item in inspectableItems {
            guard let batchIndex = inspectionPositions[item.id] else {
                continue
            }
            let inspection = inspections[EnginePaths.canonical(item.url)]
                ?? .unavailable(detail: "Kontrola vstupného dokumentu nevrátila výsledok.")
            batchItems[batchIndex].inputSignatureState = inspection.state
            batchItems[batchIndex].inputSignatureDetail = inspection.detail
            guard inspection.state == .invalid else { continue }
            batchItems[batchIndex].state = .failed
            batchItems[batchIndex].errorMessage = inspection.detail
        }

        // An eID already known by its certificate is not read again: that would cost a BOK
        // entry, and the engine signs with exactly that certificate or not at all.
        let requiresCertificateResolution = identity.requiresPIN
            || discoveredIdentityID.hasPrefix(EngineBridgeSigningProvider.syntheticIdentityIDPrefix)
        guard !identity.requiresPIN || !pin.isEmpty else {
            blockingErrors.append("Pre vybraný certifikát je potrebný PIN.")
            finishBatchPreflight(blockingErrors: blockingErrors)
            return
        }
        if requiresCertificateResolution {
            let resolved = await middlewareInput.during(EIDKeyboardHandoff.applies(to: identity)) {
                await signingProvider.resolveIdentities(pin: pin)
            }
            guard batchGeneration == generation else { return }
            if let resolved, !resolved.isEmpty {
                identities = resolved
                if let matching = resolved.first(where: { $0.id == discoveredIdentityID }) {
                    identity = matching
                } else if discoveredIdentityID.hasPrefix(
                    EngineBridgeSigningProvider.syntheticIdentityIDPrefix) {
                    guard let authoritativeID = defaultIdentityID(in: resolved, preferred: preferredIdentityID),
                          let authoritative = resolved.first(where: { $0.id == authoritativeID }) else {
                        blockingErrors.append("Po overení PIN nie je dostupný podpisový certifikát.")
                        finishBatchPreflight(blockingErrors: blockingErrors)
                        return
                    }
                    identity = authoritative
                    selectedIdentityID = authoritative.id
                } else {
                    blockingErrors.append("Vybraný certifikát sa po overení PIN nedal nájsť.")
                    finishBatchPreflight(blockingErrors: blockingErrors)
                    return
                }
            } else {
                identities = []
                blockingErrors.append("Po overení PIN nie je dostupný podpisový certifikát.")
            }
        }

        let identityID = identity.id
        let effectiveVisualPage = visualPlacement?.pageIndex ?? signaturePage
        if let firstItem = selectedItems.first(where: {
            !ExistingSignatureGuard.hasContainerExtension($0.url.lastPathComponent)
        }) ?? selectedItems.first {
            let defaultName = firstItem.url.deletingPathExtension().lastPathComponent + "_podpisane"
            // Keep a name the person typed; follow the default otherwise.
            if batchContainerName.isEmpty || batchContainerName == batchContainerDefaultName {
                batchContainerName = defaultName
            }
            batchContainerDefaultName = defaultName
        }
        var snapshot = BatchSettingsSnapshot(
            outputFormat: outputFormat,
            asicPackaging: batchASiCPackaging,
            containerStem: nil,
            includeQualifiedTimestamp: addsQualifiedTimestamp(viaMobile: false),
            tsaURL: addsQualifiedTimestamp(viaMobile: false)
                ? timestampAuthority(for: outputFormat, documentCount: batchItems.count).url : nil,
            convertToPDFA: convertToPDFA,
            pdfaMode: pdfaMode,
            selectedIdentityID: identityID,
            identityLabel: identity.label,
            identityIsQualified: identity.isQualified,
            includeVisibleSignature: takesVisualMark,
            visualMarkArtwork: visualMarkArtwork,
            visualPlacement: visualPlacement,
            visualSignatureLayout: visualSignatureLayout,
            signaturePage: effectiveVisualPage,
            signatureRect: signatureRect)
        applyCurrentBatchOptions(to: &snapshot)

        if let optionsError = Self.batchOptionsError(for: snapshot) {
            blockingErrors.append(optionsError)
        }

        if snapshot.includeVisibleSignature {
            if let placementError = Self.validateBatchVisualPlacement(
                placement: snapshot.visualPlacement,
                normalizedRect: snapshot.signatureRect,
                pageCount: nil) {
                blockingErrors.append(placementError)
            } else if let placement = snapshot.visualPlacement {
                let stampPositions = Self.firstPositions(in: batchItems)
                let shownURL = document == nil ? nil : sourceURL
                for item in selectedItems {
                    guard let document = documents[item.id],
                          let batchIndex = stampPositions[item.id] else { continue }
                    batchItems[batchIndex].stampPlan = planStamp(
                        placement, rect: snapshot.signatureRect, in: document, isShown: item.url == shownURL)
                    // Reading the pages takes a moment each, the window must stay alive.
                    await Task.yield()
                    guard batchGeneration == generation else { return }
                }
                applyStampPlans(for: snapshot)
            }
            if !signingProviderIsDemo && snapshot.selectedIdentityID.isEmpty {
                blockingErrors.append("Certifikát pre vizuálny podpis nie je dostupný.")
            }
        }

        if let planningError = planBatchOutputs(for: snapshot) {
            blockingErrors.append(planningError)
        }

        guard blockingErrors.isEmpty else {
            finishBatchPreflight(blockingErrors: blockingErrors)
            return
        }

        batchSettingsSnapshot = snapshot
        batchPIN = pin.isEmpty ? nil : pin
        batchPhase = .ready
        // An option may have changed while the pages were read.
        refreshReadyBatchOptions()
        }
    /// Takes the batch card's current options (format, packaging, container name,
    /// timestamp, PDF/A) into a ready batch without reading the card again: only the
    /// planned outputs change. Options that cannot be signed keep the batch ready but
    /// stop it from starting (`batchOptionsError`).
    func refreshReadyBatchOptions() {
        guard batchPhase == .ready, var snapshot = batchSettingsSnapshot else { return }
        applyCurrentBatchOptions(to: &snapshot)
        batchSettingsSnapshot = snapshot
        applyStampPlans(for: snapshot)
        let planningError = planBatchOutputs(for: snapshot)
        batchOptionsError = Self.batchOptionsError(for: snapshot) ?? planningError
    }

    /// Each document gets its own page: the place chosen in one preview keeps its meaning
    /// ("the last page", "page 2") in documents of other lengths. A place the app found is
    /// looked for again, because every document ends elsewhere.
    private func planStamp(_ placement: VisibleSignaturePlacement, rect: NormalizedRect,
                           in document: PDFDocument, isShown: Bool) -> BatchItem.StampPlan {
        let resolved = Self.resolveBatchStampPage(
            chosenPageIndex: placement.pageIndex,
            chosenDocumentPageCount: visualPlacementPageCount,
            targetPageCount: document.pageCount)
        var plan = BatchItem.StampPlan(pageIndex: resolved.pageIndex, rect: rect, note: resolved.note)
        if let page = document.page(at: resolved.pageIndex), !isShown {
            let finder = BlankSpaceFinder()
            var isFree = true
            if visualPlacementIsAutomatic, let place = finder.place(on: page, aspect: visualMarkAspect) {
                plan.rect = PDFCoordinateConverter().displayedRect(
                    place.rect, cropBox: page.bounds(for: .cropBox), pageRotation: page.rotation)
                isFree = place.isFree
            } else {
                isFree = finder.isFree(plan.rect, on: page)
            }
            if !isFree {
                plan.note = [plan.note ?? "Vizuálny podpis: strana \(plan.pageIndex + 1).",
                             "Skontrolujte, či neprekrýva text."].joined(separator: " ")
            }
        }
        var target = placement
        target.pageIndex = plan.pageIndex
        plan.error = Self.validateBatchVisualPlacement(
            placement: target, normalizedRect: plan.rect, pageCount: document.pageCount,
            pageBounds: document.page(at: plan.pageIndex)?.bounds(for: .cropBox))
        return plan
    }

    /// The format decides which documents can take the mark, and it may change after the check.
    private func applyStampPlans(for snapshot: BatchSettingsSnapshot) {
        guard snapshot.includeVisibleSignature else { return }
        for index in batchItems.indices {
            let item = batchItems[index]
            guard let plan = item.stampPlan, !item.stampOmitted,
                  item.state == .pending || (item.state == .failed && item.stampUnavailable) else { continue }
            let redraws = snapshot.outputFormat == .attachedASIC
            batchItems[index].stampPageIndex = redraws && item.isSignedPDF ? nil : plan.pageIndex
            batchItems[index].stampNote = redraws && item.isSignedPDF
                ? "Bez vizuálneho podpisu, dokument je už podpísaný." : plan.note
            let problem = redraws && item.isSignedPDF ? nil : plan.error ?? (redraws ? item.stampObstacle : nil)
            batchItems[index].state = problem == nil ? .pending : .failed
            batchItems[index].errorMessage = problem
            batchItems[index].stampUnavailable = problem != nil
        }
        updateBatchCounts()
    }

    private func applyCurrentBatchOptions(to snapshot: inout BatchSettingsSnapshot) {
        snapshot.outputFormat = outputFormat
        snapshot.asicPackaging = batchASiCPackaging
        snapshot.containerStem = outputFormat == .attachedASIC && batchASiCPackaging == .combined
            ? (Self.containerStem(from: batchContainerName)
                ?? Self.containerStem(from: batchContainerDefaultName)
                ?? "podpisane")
            : nil
        // A batch signs with the card only.
        snapshot.includeQualifiedTimestamp = addsQualifiedTimestamp(viaMobile: false)
        snapshot.includeContentTimestamp = addsContentTimestamp(viaMobile: false)
        snapshot.tsaURL = snapshot.includeQualifiedTimestamp || snapshot.includeContentTimestamp
            ? timestampAuthority(for: snapshot.outputFormat, documentCount: batchItems.count).url : nil
        snapshot.convertToPDFA = convertToPDFA
        snapshot.pdfaMode = pdfaMode
    }

    private static func batchOptionsError(for snapshot: BatchSettingsSnapshot) -> String? {
        guard snapshot.includeQualifiedTimestamp || snapshot.includeContentTimestamp,
              snapshot.tsaURL.flatMap({ URL(string: $0)?.scheme }) == nil else { return nil }
        return "Adresa služby časovej pečiatky nie je platná."
    }

    /// A file name stem for the shared container: the typed name without ".asice",
    /// sanitized; nil when nothing usable is left.
    static func containerStem(from name: String) -> String? {
        var trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasSuffix(".asice") {
            trimmed = String(trimmed.dropLast(".asice".count))
        }
        let sanitized = ASiCEPackager.sanitizedFileName(trimmed)
        return sanitized.isEmpty ? nil : sanitized
    }

    /// Plans the output of every pending item: one shared container for a combined
    /// ASiC-E, else a `_podpisane` sibling each. Returns an error that blocks the batch.
    private func planBatchOutputs(for snapshot: BatchSettingsSnapshot) -> String? {
        let pendingIndices = batchItems.indices.filter { batchItems[$0].state == .pending }
        if let containerStem = snapshot.containerStem {
            guard let firstIndex = pendingIndices.first else { return nil }
            let firstURL = batchItems[firstIndex].url
            do {
                let planned = try outputService.previewUniqueSibling(
                    for: firstURL,
                    in: outputDirectory(for: firstURL),
                    stem: containerStem,
                    stemSuffix: "",
                    outputExtension: "asice")
                for index in pendingIndices {
                    batchItems[index].plannedOutputURL = planned
                }
                return nil
            } catch {
                return "Cieľový spoločný ASiC-E výstup sa nepodarilo pripraviť."
            }
        }
        let outputExtension = snapshot.outputFormat == .embeddedPAdES ? "pdf" : "asice"
        var preview = OutputService.PreviewBatch()
        for index in pendingIndices {
            let url = batchItems[index].url
            do {
                let planned = try outputService.previewUniqueSibling(
                    for: url,
                    in: outputDirectory(for: url),
                    stemSuffix: "_podpisane",
                    outputExtension: outputExtension,
                    batch: &preview)
                batchItems[index].plannedOutputURL = planned
            } catch {
                batchItems[index].plannedOutputURL = nil
                batchItems[index].state = .failed
                batchItems[index].errorMessage = "Cieľový výstup sa nepodarilo pripraviť."
            }
        }
        return nil
    }

    private func finishBatchPreflight(blockingErrors: [String]) {
        guard !blockingErrors.isEmpty else {
            batchPhase = .ready
            return
        }
        let message = blockingErrors.joined(separator: " ")
        for index in batchItems.indices {
            batchItems[index].state = .failed
            batchItems[index].errorMessage = message
        }
        batchFailedCount = batchItems.count
        batchPhase = .idle
        lastError = message
        batchSettingsSnapshot = nil
        batchOptionsError = nil
        batchPIN = nil
    }

    func startBatch() async {
        guard !externalSigningIsBusy() else { lastError = "Chevron7 už spracúva inú požiadavku na podpis."; return }
        guard batchPhase == .ready, !isResolvingCertificate,
              batchOptionsError == nil,
              let snapshot = batchSettingsSnapshot,
              !batchItems.isEmpty else { return }

        let generation = UUID()
        batchGeneration = generation
        batchErrorDecisionRequest = nil
        batchStopsAfterCurrent = false
        batchPhase = .signing
        lastError = nil
        let pin = batchPIN
        if snapshot.outputFormat == .attachedASIC, snapshot.containerStem != nil {
            await signCombinedASiCBatch(snapshot: snapshot, pin: pin, generation: generation)
            return
        }


        for index in batchItems.indices {
            guard batchGeneration == generation else { return }
            guard batchItems[index].state == .pending else { continue }
            if batchStopsAfterCurrent { break }
            batchCurrentIndex = index
            batchItems[index].state = .signing
            batchItems[index].errorMessage = nil
            if let queueIndex = queue.firstIndex(where: { $0.id == batchItems[index].id }) {
                queue[queueIndex].status = .signing
            }

            do {
                let output = try await signBatchItem(
                    batchItems[index], snapshot: snapshot, pin: pin, generation: generation)
                guard batchGeneration == generation else { return }
                batchItems[index].state = .signed
                batchItems[index].outputURL = output.outputURL
                batchItems[index].errorMessage = nil
                if let queueIndex = queue.firstIndex(where: { $0.id == batchItems[index].id }) {
                    queue[queueIndex].status = .signed
                    queue[queueIndex].signedOutputURL = output.outputURL
                    queue[queueIndex].errorMessage = nil
                }
                updateBatchCounts()
            } catch is BatchCancellationError {
                return
            } catch {
                guard batchGeneration == generation, batchPhase == .signing else { return }
                if error is CancellationError { cancelBatch(); return }
                let message = error.localizedDescription
                let unconfirmed = (error as? SigningError) == .signatureOutcomeUnknown
                batchItems[index].signatureUnconfirmed = unconfirmed
                batchItems[index].state = .failed
                batchItems[index].errorMessage = message
                if let queueIndex = queue.firstIndex(where: { $0.id == batchItems[index].id }) {
                    queue[queueIndex].status = unconfirmed ? .unconfirmed : .failed
                    queue[queueIndex].errorMessage = message
                }
                batchFailedCount = batchCounts.failed
                // The person already asked to stop: nothing is left to decide.
                if batchStopsAfterCurrent { break }
                batchErrorDecisionRequest = BatchFailureDecisionRequest(
                    itemID: batchItems[index].id,
                    displayName: batchItems[index].displayName,
                    title: unconfirmed ? "Výsledok podpisu nie je potvrdený" : "Podpis dokumentu zlyhal",
                    errorMessage: message)
                let decision = await withCheckedContinuation { continuation in
                    batchDecisionContinuation = continuation
                }
                guard batchGeneration == generation else { return }
                batchErrorDecisionRequest = nil
                if decision == .stopBatch {
                    for remaining in (index + 1)..<batchItems.count
                    where batchItems[remaining].state == .pending {
                        batchItems[remaining].state = .skipped
                    }
                    break
                }
            }
        }

        guard batchGeneration == generation else { return }
        batchCurrentIndex = nil
        if batchStopsAfterCurrent {
            for index in batchItems.indices where batchItems[index].state == .pending {
                batchItems[index].state = .cancelled
            }
            batchPhase = .cancelled
        } else {
            batchPhase = .completed
        }
        updateBatchCounts()
        batchPIN = nil
    }

    /// Stops a running batch once the document being signed is written: its signature
    /// is kept, the documents after it are not started. A failure waiting for the
    /// person's decision counts as "stop". Unlike `cancelBatch`, nothing in flight is
    /// discarded, so a file on disk is always reported as signed.
    func stopBatchAfterCurrent() {
        guard batchPhase == .signing else { return }
        batchStopsAfterCurrent = true
        if batchErrorDecisionRequest != nil { decideBatchFailure(.stopBatch) }
    }

    func decideBatchFailure(_ decision: BatchFailureDecision) {
        guard batchErrorDecisionRequest != nil else { return }
        batchErrorDecisionRequest = nil
        batchDecisionContinuation?.resume(returning: decision)
        batchDecisionContinuation = nil
    }

    func cancelBatch() {
        guard batchPhase == .preflighting || batchPhase == .ready || batchPhase == .signing else { return }
        invalidateBatchWork()
        var cancelledIDs = Set<UUID>()
        for index in batchItems.indices where batchItems[index].state == .pending
            || batchItems[index].state == .signing {
            cancelledIDs.insert(batchItems[index].id)
            batchItems[index].state = .cancelled
        }
        for index in queue.indices where cancelledIDs.contains(queue[index].id)
            && queue[index].status != .signed {
            queue[index].status = .ready
            queue[index].errorMessage = nil
        }
        batchCurrentIndex = nil
        batchErrorDecisionRequest = nil
        batchPIN = nil
        batchPhase = .cancelled
        updateBatchCounts()
    }

    func retryFailedBatchItems() async {
        guard batchPhase == .completed || batchPhase == .cancelled else { return }
        let previousItems = batchItems
        let failedIDs = previousItems.filter(\.canRetry).map(\.id)
        guard !failedIDs.isEmpty else { return }
        await prepareBatch(ids: failedIDs)
        guard batchPhase == .ready else { return }
        let preparedByID = Dictionary(uniqueKeysWithValues: batchItems.map { ($0.id, $0) })
        batchItems = previousItems.map { preparedByID[$0.id] ?? $0 }
        updateBatchCounts()
        // Retry only the bytes the user already approved. A replacement needs new consent.
        if previousItems.contains(where: { old in
            old.canRetry && preparedByID[old.id]?.reviewedDigest != old.reviewedDigest
        }) {
            lastError = "Obsah dávky sa zmenil. Pred podpisom znova skontrolujte dokumenty."
            return
        }
        await startBatch()
    }

    private func invalidateBatchWork() {
        batchGeneration = UUID()
        batchDecisionContinuation?.resume(returning: .stopBatch)
        batchDecisionContinuation = nil
    }

    private func signCombinedASiCBatch(
        snapshot: BatchSettingsSnapshot,
        pin: String?,
        generation: UUID
    ) async {
        do {
            try checkBatchGeneration(generation)
            let selectedItems = batchItems.filter { $0.state == .pending }
            guard let firstItem = selectedItems.first else {
                throw SigningError.signingFailed("Na podpisovanie nebol vybraný žiadny dokument.")
            }

            var entries: [ASiCEPackager.Entry] = []
            var usedNames = Set<String>()
            for item in selectedItems {
                try checkBatchDispatch(generation)
                let (original, document) = try Self.reviewedPDF(item)
                var pdfData = original
                // A signed PDF goes in untouched: the stamp and PDF/A rewrite would drop its signature.
                let keepsBytes = ExistingSignatureGuard.pdfContainsSignature(pdfData)
                if let stampPage = Self.batchStampPage(for: item, snapshot: snapshot),
                   let markArtwork = snapshot.visualMarkArtwork, !keepsBytes {
                    let stamp = VisibleSignatureStamper.StampData(
                        fullName: snapshot.identityLabel,
                        timestamp: Date(),
                        pageIndex: stampPage,
                        normalizedRect: item.stampPlan?.rect ?? snapshot.signatureRect,
                        artwork: markArtwork,
                        rotationDegrees: snapshot.visualPlacement?.rotationDegrees ?? 0,
                        certificateName: snapshot.identityLabel,
                        certificateQualification: snapshot.identityIsQualified
                            ? "Kvalifikovaný elektronický podpis" : nil,
                        timestampAuthorityName: snapshot.includeQualifiedTimestamp
                            ? (settings.availableTSAServers.first { $0.url == snapshot.tsaURL }?.name ?? snapshot.tsaURL)
                            : nil,
                        layout: snapshot.visualSignatureLayout)
                    do {
                        pdfData = try await Self.stampPDFData(
                            pdfData, stamp: stamp, includeTimestamp: snapshot.includeQualifiedTimestamp, stamper: stamper)
                    } catch let error as VisualMarkError {
                        // Nothing was signed yet: go back to the check and let the person decide about
                        // this one. The PIN stays with the ready batch, as after the check.
                        try checkBatchGeneration(generation)
                        if let index = batchItems.firstIndex(where: { $0.id == item.id }) {
                            batchItems[index].stampObstacle = error.localizedDescription
                        }
                        applyStampPlans(for: snapshot)
                        lastError = "\(item.displayName): \(error.localizedDescription)"
                        batchCurrentIndex = nil
                        batchPhase = .ready
                        return
                    }
                }
                if snapshot.convertToPDFA, !keepsBytes {
                    let pdfaDocument = PDFDocument(data: pdfData) ?? document
                    pdfData = try PDFAConverter().convert(
                        document: pdfaDocument,
                        mode: .rasterGuaranteed,
                        title: item.url.deletingPathExtension().lastPathComponent)
                    guard PDFAValidator().validate(pdfData).isValid else {
                        throw SigningError.signingFailed("Konverzia do PDF/A zlyhala pri súbore \(item.displayName).")
                    }
                }
                let baseName = item.url.deletingPathExtension().lastPathComponent
                var entryName = "\(baseName).pdf"
                var suffix = 2
                while !usedNames.insert(entryName).inserted {
                    entryName = "\(baseName) (\(suffix)).pdf"
                    suffix += 1
                }
                entries.append(.init(path: entryName, data: pdfData))
            }

            guard let firstData = entries.first?.data else {
                throw SigningError.signingFailed("Dávka neobsahuje žiadne PDF dáta.")
            }
            try checkBatchGeneration(generation)
            try Task.checkCancellation()
            let signed = try await middlewareInput.during(asksEIDForBOK(snapshot.selectedIdentityID)) {
                try checkBatchDispatch(generation)
                return try await signingProvider.sign(SigningRequest(
                    pdfData: firstData,
                    identityID: snapshot.selectedIdentityID,
                    includeTimestamp: snapshot.includeQualifiedTimestamp,
                    tsaURL: snapshot.tsaURL,
                    outputFormat: .attachedASIC,
                    pin: pin,
                    extraFiles: entries,
                    filename: entries.first?.path,
                    // One ASiC-E with every PDF as its own data object, not a packaged
                    // container nested inside the signed one.
                    signsExtraFilesAsDataObjects: true,
                    includeContentTimestamp: snapshot.includeContentTimestamp))
            }
            try checkBatchGeneration(generation)
            let saved = try saveOutput(signed, for: firstItem.url, format: .attachedASIC,
                                       stem: snapshot.containerStem)
            for index in batchItems.indices where batchItems[index].state == .pending {
                batchItems[index].state = .signed
                batchItems[index].outputURL = saved
                batchItems[index].plannedOutputURL = saved
                batchItems[index].errorMessage = nil
                if let queueIndex = queue.firstIndex(where: { $0.id == batchItems[index].id }) {
                    queue[queueIndex].status = .signed
                    queue[queueIndex].signedOutputURL = saved
                    queue[queueIndex].errorMessage = nil
                }
            }
            updateBatchCounts()
            batchCurrentIndex = nil
            batchPhase = .completed
            batchPIN = nil
        } catch is BatchCancellationError {
            return
        } catch {
            guard batchGeneration == generation, batchPhase == .signing else { return }
            if error is CancellationError { cancelBatch(); return }
            let message = error.localizedDescription
            let unconfirmed = (error as? SigningError) == .signatureOutcomeUnknown
            for index in batchItems.indices where batchItems[index].state == .pending {
                batchItems[index].signatureUnconfirmed = unconfirmed
                batchItems[index].state = .failed
                batchItems[index].errorMessage = message
                if let queueIndex = queue.firstIndex(where: { $0.id == batchItems[index].id }) {
                    queue[queueIndex].status = unconfirmed ? .unconfirmed : .failed
                    queue[queueIndex].errorMessage = message
                }
            }
            batchFailedCount = batchCounts.failed
            batchPhase = .completed
            batchPIN = nil
        }
    }

    /// The bytes sent for signing must match the preview or batch review, including
    /// any existing signatures. Never substitute a PDFKit rewrite for a missing file.
    private static func reviewedBytes(at url: URL, matching digest: SHA256.Digest?) throws -> Data {
        guard let digest, let data = try? Data(contentsOf: url), SHA256.hash(data: data) == digest else {
            throw SigningError.signingFailed(
                "Súbor „\(url.lastPathComponent)“ sa zmenil alebo už nie je dostupný. Otvorte ho znova a skontrolujte.")
        }
        return data
    }

    /// The page that takes this item's stamp, or nil when the item is signed without one.
    static func batchStampPage(for item: BatchItem, snapshot: BatchSettingsSnapshot) -> Int? {
        guard snapshot.includeVisibleSignature, !item.stampOmitted else { return nil }
        if item.isSignedPDF, snapshot.outputFormat == .attachedASIC { return nil }
        return item.stampPageIndex ?? snapshot.visualPlacement?.pageIndex ?? snapshot.signaturePage
    }

    /// The person's answer to a document that cannot take the stamp: sign it without one.
    /// Only that document changes; the rest of the batch keeps its stamp.
    func signBatchItemWithoutVisualStamp(_ id: UUID) {
        guard batchPhase == .ready, let snapshot = batchSettingsSnapshot,
              let index = batchItems.firstIndex(where: { $0.id == id }),
              batchItems[index].state == .failed, batchItems[index].stampUnavailable else { return }
        batchItems[index].state = .pending
        batchItems[index].errorMessage = nil
        batchItems[index].stampUnavailable = false
        batchItems[index].stampOmitted = true
        batchItems[index].stampPageIndex = nil
        batchItems[index].stampNote = "Bez vizuálneho podpisu, podľa vašej voľby."
        lastError = nil
        batchFailedCount = batchCounts.failed
        let planningError = planBatchOutputs(for: snapshot)
        batchOptionsError = Self.batchOptionsError(for: snapshot) ?? planningError
    }

    private static func reviewedPDF(_ item: BatchItem) throws -> (Data, PDFDocument) {
        let secured = item.url.startAccessingSecurityScopedResource()
        defer { if secured { item.url.stopAccessingSecurityScopedResource() } }
        let data = try reviewedBytes(at: item.url, matching: item.reviewedDigest)
        guard let document = PDFDocument(data: data) else {
            throw SigningError.signingFailed("Súbor „\(item.displayName)“ sa nepodarilo otvoriť ako PDF.")
        }
        return (data, document)
    }

    private struct BatchCancellationError: Error {}

    private struct BatchSigningOutput {
        let result: SignedConversionResult
        let outputURL: URL
        let outputDirectory: URL
        let pdfaPrepared: Bool
        let pdfaAfterSign: Bool
    }

    private func signBatchItem(
        _ item: BatchItem,
        snapshot: BatchSettingsSnapshot,
        pin: String?,
        generation: UUID
    ) async throws -> BatchSigningOutput {
        try checkBatchGeneration(generation)
        let (original, document) = try Self.reviewedPDF(item)
        var pdfData = original
        // A signed PDF goes in untouched: the stamp and PDF/A rewrite would drop its signature.
        let rewritesPDF = !ExistingSignatureGuard.pdfContainsSignature(pdfData)
        var didPreparePDFA = false
        var visualStampWasPreapplied = false
        let stampPage = Self.batchStampPage(for: item, snapshot: snapshot)
        if rewritesPDF,
           let stampPage, let markArtwork = snapshot.visualMarkArtwork,
           snapshot.outputFormat == .attachedASIC {
            let stamp = VisibleSignatureStamper.StampData(
                fullName: snapshot.identityLabel,
                timestamp: Date(),
                pageIndex: stampPage,
                normalizedRect: item.stampPlan?.rect ?? snapshot.signatureRect,
                artwork: markArtwork,
                rotationDegrees: snapshot.visualPlacement?.rotationDegrees ?? 0,
                certificateName: snapshot.identityLabel,
                certificateQualification: snapshot.identityIsQualified
                    ? "Kvalifikovaný elektronický podpis" : nil,
                timestampAuthorityName: snapshot.includeQualifiedTimestamp
                    ? (settings.availableTSAServers.first { $0.url == snapshot.tsaURL }?.name ?? snapshot.tsaURL)
                    : nil,
                layout: snapshot.visualSignatureLayout)
            try checkBatchGeneration(generation)
            pdfData = try await Self.stampPDFData(
                pdfData, stamp: stamp, includeTimestamp: snapshot.includeQualifiedTimestamp, stamper: stamper)
            visualStampWasPreapplied = true
        }

        if rewritesPDF, snapshot.convertToPDFA {
            let mode: PDFAConversionMode =
                snapshot.outputFormat == .embeddedPAdES || visualStampWasPreapplied
                ? .rasterGuaranteed
                : snapshot.pdfaMode
            let pdfaDocument = PDFDocument(data: pdfData) ?? document
            pdfData = try PDFAConverter().convert(
                document: pdfaDocument, mode: mode,
                title: item.url.deletingPathExtension().lastPathComponent)
            var check = PDFAValidator().validate(pdfData)
            if !check.isValid {
                pdfData = try PDFAConverter().convert(
                    document: PDFDocument(data: pdfData) ?? pdfaDocument,
                    mode: .rasterGuaranteed,
                    title: item.url.deletingPathExtension().lastPathComponent)
                check = PDFAValidator().validate(pdfData)
            }
            guard check.isValid else {
                throw SigningError.signingFailed(
                    "Konverzia do PDF/A zlyhala: \(check.issues.joined(separator: "; ")).")
            }
            didPreparePDFA = true
        }

        let visualStamp: VisualStampSpec?
        if let stampPage, let markArtwork = snapshot.visualMarkArtwork,
           snapshot.outputFormat == .embeddedPAdES {
            visualStamp = VisualStampSpec(
                fullName: snapshot.identityLabel,
                timestamp: Date(),
                pageIndex: stampPage,
                normalizedRect: didPreparePDFA
                    ? Self.markRect(item.stampPlan?.rect ?? snapshot.signatureRect, on: document, page: stampPage, movedTo: pdfData)
                    : item.stampPlan?.rect ?? snapshot.signatureRect,
                artwork: markArtwork,
                // Batch placement is always relative to the current target page.
                pdfPageRect: nil,
                rotationDegrees: snapshot.visualPlacement?.rotationDegrees ?? 0,
                qualification: snapshot.identityIsQualified
                    ? "Kvalifikovaný elektronický podpis" : nil,
                certificateName: snapshot.identityLabel,
                timestampAuthorityName: snapshot.includeQualifiedTimestamp
                    ? (settings.availableTSAServers.first { $0.url == snapshot.tsaURL }?.name ?? snapshot.tsaURL)
                    : nil,
                layout: snapshot.visualSignatureLayout)
        } else {
            visualStamp = nil
        }
        let request = SigningRequest(
            pdfData: pdfData,
            identityID: snapshot.selectedIdentityID,
            includeTimestamp: snapshot.includeQualifiedTimestamp,
            tsaURL: snapshot.tsaURL,
            outputFormat: snapshot.outputFormat,
            pin: pin,
            extraFiles: [ASiCEPackager.Entry(path: item.url.lastPathComponent, data: pdfData)],
            visualStamp: visualStamp,
            filename: item.url.lastPathComponent,
            signsExtraFilesAsDataObjects: true,
            includeContentTimestamp: snapshot.includeContentTimestamp)
        try checkBatchGeneration(generation)
        try Task.checkCancellation()
        let signed = try await middlewareInput.during(asksEIDForBOK(snapshot.selectedIdentityID)) {
            try checkBatchDispatch(generation)
            return try await signingProvider.sign(request)
        }
        try checkBatchGeneration(generation)
        let saved = try saveOutput(signed, for: item.url, format: snapshot.outputFormat)
        return BatchSigningOutput(
            result: signed,
            outputURL: saved,
            outputDirectory: saved.deletingLastPathComponent(),
            pdfaPrepared: didPreparePDFA,
            pdfaAfterSign: PDFAValidator().validate(signed.pdfData).isValid
                || (signed.asicData != nil && didPreparePDFA))
    }

    /// The page of a batch document that takes the stamp chosen on page `chosenPageIndex`
    /// of a document with `chosenDocumentPageCount` pages. A stamp on the last page stays
    /// on the last page; another page keeps its number while the document has it, and
    /// goes to the last page otherwise. `note` tells the person when the page differs.
    static func resolveBatchStampPage(
        chosenPageIndex: Int,
        chosenDocumentPageCount: Int?,
        targetPageCount: Int
    ) -> (pageIndex: Int, note: String?) {
        guard targetPageCount > 0 else { return (max(chosenPageIndex, 0), nil) }
        let lastPage = targetPageCount - 1
        let chosen = max(chosenPageIndex, 0)
        if let chosenDocumentPageCount, chosenDocumentPageCount > 0,
           chosen >= chosenDocumentPageCount - 1 {
            guard lastPage != chosen else { return (lastPage, nil) }
            return (lastPage, "Vizuálny podpis: posledná strana (\(targetPageCount)).")
        }
        guard chosen > lastPage else { return (chosen, nil) }
        return (lastPage, "Vizuálny podpis: posledná strana (\(targetPageCount)), "
            + "dokument nemá stranu \(chosen + 1).")
    }

    static func validateBatchVisualPlacement(
        placement: VisibleSignaturePlacement?,
        normalizedRect: NormalizedRect,
        pageCount: Int?,
        pageBounds: CGRect? = nil
    ) -> String? {
        guard let placement else {
            return "Vizuálny podpis vyžaduje explicitné umiestnenie."
        }
        guard placement.pageIndex >= 0,
              placement.rotationDegrees.isFinite else {
            return "Vizuálny podpis nemá platné umiestnenie."
        }
        guard normalizedRect.x.isFinite,
              normalizedRect.y.isFinite,
              normalizedRect.width.isFinite,
              normalizedRect.height.isFinite,
              normalizedRect.x >= 0,
              normalizedRect.y >= 0,
              normalizedRect.width > 0,
              normalizedRect.height > 0,
              normalizedRect.x + normalizedRect.width <= 1,
              normalizedRect.y + normalizedRect.height <= 1 else {
            return "Vizuálny podpis nemá platné relatívne umiestnenie."
        }
        if let pageCount, placement.pageIndex >= pageCount {
            return "Umiestnenie vizuálneho podpisu nie je dostupné na tejto strane."
        }
        if pageCount != nil {
            guard let pageBounds,
                  pageBounds.width.isFinite,
                  pageBounds.height.isFinite,
                  pageBounds.width > 0,
                  pageBounds.height > 0 else {

                return "Cieľová strana PDF nemá platné rozmery."
            }
        }
        return nil
    }
    private func previewDocument(for url: URL, data bytes: Data? = nil) -> PDFDocument? {
        guard let data = bytes ?? (try? Data(contentsOf: url)) else { return nil }
        if !ExistingSignatureGuard.hasContainerExtension(url.lastPathComponent) {
            return PDFDocument(data: data)
        }
        guard let pdfData = ASiCEContainerVerifier.extractPDFData(data) else {
            return nil
        }
        return PDFDocument(data: pdfData)
    }

    /// Before dispatch Stop can still cancel the work. Once sent, keep the generation
    /// alive until the provider returns so even a lost reply stays out of Sign All.
    private func checkBatchDispatch(_ generation: UUID) throws {
        try checkBatchGeneration(generation)
        try Task.checkCancellation()
        if batchStopsAfterCurrent {
            cancelBatch()
            throw BatchCancellationError()
        }
    }

    private func checkBatchGeneration(_ generation: UUID) throws {
        guard batchGeneration == generation else { throw BatchCancellationError() }
    }

    static func stampPDFData(
        _ data: Data,
        stamp: VisibleSignatureStamper.StampData,
        includeTimestamp: Bool,
        stamper: VisibleSignatureStamper
    ) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try stamper.stamped(data, stamp: stamp, includeTimestamp: includeTimestamp)
        }.value
    }

    /// The guaranteed PDF/A turns a page into an upright picture of its whole media box, so the
    /// place chosen on the visible part of a page moves with it. The other one keeps the page.
    static func markRect(_ rect: NormalizedRect, on source: PDFDocument, page index: Int,
                         movedTo converted: Data) -> NormalizedRect {
        guard let page = source.page(at: index), let result = PDFDocument(data: converted)?.page(at: index)
        else { return rect }
        let crop = page.bounds(for: .cropBox), size = result.bounds(for: .cropBox).size
        if result.rotation == page.rotation, abs(size.width - crop.width) < 1, abs(size.height - crop.height) < 1 {
            return rect
        }
        return PDFCoordinateConverter().displayedRect(
            rect, movedFrom: crop, to: page.bounds(for: .mediaBox), pageRotation: page.rotation)
    }

    func outputDirectory(for url: URL) -> URL {
        let directory = url.deletingLastPathComponent()
        guard !DroppedFileURL.isStagedCopy(url), FileManager.default.isWritableFile(atPath: directory.path)
        else { return settingsStore.outputDirectory }
        return directory
    }

    /// The caller checks cancellation after the last await. Reservation, write and
    /// exclusive publication stay synchronous so no other session can take over.
    private func saveOutput(_ signed: SignedConversionResult, for source: URL,
                            format: SigningOutputFormat, stem: String? = nil) throws -> URL {
        let data: Data
        let ext: String
        switch format {
        case .embeddedPAdES:
            data = signed.pdfData
            ext = "pdf"
        case .attachedASIC:
            guard let container = signed.asicData else {
                throw SigningError.signingFailed("Podpisová služba nevytvorila kontajner ASiC-E.")
            }
            data = container
            ext = "asice"
        }
        let directory = outputDirectory(for: source)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let reservation = try outputService.reserveUniqueSibling(
            for: source, in: directory, stem: stem, stemSuffix: stem == nil ? "_podpisane" : "",
            outputExtension: ext)
        do {
            try data.write(to: reservation.temporaryURL, options: [.atomic])
            try outputService.finalize(reservation)
            return reservation.finalURL
        } catch {
            outputService.discard(reservation)
            throw error
        }
    }

    var stampDisplayName: String {
        displayName()
    }

    func displayName() -> String {
        if let identity = identities.first(where: { $0.id == selectedIdentityID }),
           identity.label != "DEMO podpis (vývojový režim)" {
            return identity.label
        }
        return "Elektronický podpis Chevron7"
    }

    func addCustomTSA(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var next = settingsStore.settings
        if !next.customTSAServers.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            next.customTSAServers.append(trimmed)
        }
        next.selectedTSAURL = trimmed
        settingsStore.settings = next
    }

    /// Queue entries hold paths, not copies of certificates or original signing sessions.
    /// A reopened output gets its evidence from its own signature tree.
    private func clearSignatureDetails() {
        result = nil
        resultIdentity = nil
        lastMobileSigningMethod = nil
        clientMissedReceipt = false
        lastSignatureTimestamped = false
        lastSignatureContentTimestamped = false
        lastVisualMark = nil
        lastTimestampAuthority = nil
        lastTimestampQualification = nil
        pdfaPrepared = false
        pdfaAfterSign = false
    }

    func reset(keepingIdentity: Bool = true) {
        let identity = keepingIdentity ? selectedIdentityID : nil
        selectedQueueID = nil
        step = queue.isEmpty ? .intake : .prepare
        sourceURL = nil
        reviewedDigest = nil
        document = nil
        analysis = .empty()
        clearSignatureDetails()
        outputDirectory = nil
        lastError = nil
        isAnalyzing = false
        visualMarkArtwork = nil
        visualMark = nil
        visualPlacementIsAutomatic = false
        visualMarkObstacle = nil
        visualPlacement = nil
        visualPlacementPageCount = nil
        resetSignatureTrees()
        sourceSignatureKind = .unsignedPDF
        sourceByteCount = 0
        signedOutputURL = nil
        signedPreviewDocument = nil
        certificateLoadError = nil
        lastCertificateLoadPIN = nil
        selectedIdentityID = identity
        batchContainerName = ""
        batchContainerDefaultName = ""
    }
}
