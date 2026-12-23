// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Foundation
import Observation
import Chevron7Kit

/// How a request from Finder's Quick Action ended, file by file: what the CLI job
/// reports and what the notification names.
struct FileSigningOutcome: Equatable, Sendable {
    enum State: String, Sendable {
        case signed
        case failed
        /// Not a PDF, or a container: the Quick Action signs only PDFs.
        case skipped
        /// Cancelled or stopped before this file was signed.
        case notSigned
    }

    struct File: Equatable, Sendable {
        let source: URL
        var state: State
        var output: URL?
        var message: String?
    }

    var files: [File]
    /// The person cancelled; nothing after that point was written.
    var cancelled: Bool

    var signed: [File] { files.filter { $0.state == .signed } }
    var failed: [File] { files.filter { $0.state == .failed } }
}

/// The small panel the coordinator drives; tests pass one that shows nothing.
@MainActor
protocol FileSigningPresenting: AnyObject {
    func show(coordinator: FileSigningCoordinator)
    /// - Parameter returnFocus: give the keyboard back to the app that was in front
    ///   (Finder) when Chevron7 or the eID client took it; false when the main window
    ///   opens instead.
    func hide(returnFocus: Bool)
    /// Steps the panel aside while the eID client asks for the BOK in its own window.
    var middlewareInput: any MiddlewareInputHandoff { get }
}

/// Posts the result as a macOS notification.
@MainActor
protocol FileSigningNotifying: AnyObject {
    /// False when notifications are not allowed, so the panel keeps showing the result.
    func notifyFilesSigned(title: String, body: String, outputs: [URL]) async -> Bool
}

/// Signs the PDFs Finder's Quick Action names, next to their sources, without the main
/// window: a compact panel names the files, the format, the timestamp, PDF/A and the
/// certificate, takes a card's PIN (an eID's BOK goes to the eID client), and the person
/// confirms. The signing itself is the main window's batch (`SigningSessionStore`) on a
/// store of its own, so the remembered choices, the existing-signature guard, the reviewed
/// bytes and the unique `_podpisane` outputs are the same; nothing is retried by itself.
@MainActor
@Observable
final class FileSigningCoordinator {
    enum Phase: Equatable {
        case idle
        case loadingCard
        case confirming
        case preparing
        case signing
        case finished
    }

    private(set) var phase: Phase = .idle
    private(set) var store: SigningSessionStore?
    /// Files the Quick Action passed that are not PDFs.
    private(set) var skipped: [FileSigningOutcome.File] = []
    /// PDFs the check found unsignable, which the person chose to leave out.
    private(set) var setAside: [FileSigningOutcome.File] = []
    var pin = ""
    private(set) var errorText: String?
    /// The certificate on screen was the card's placeholder before its PIN; after the check
    /// the panel names the real one and asks for the confirmation again.
    private(set) var reviewsResolvedCertificate = false
    /// The final notification was posted, so a successful panel can close by itself.
    private(set) var resultWasNotified = false
    private(set) var outcome: FileSigningOutcome?
    /// The person asked to stop; the document being signed still finishes.
    private(set) var isStopping = false
    /// The output name each PDF would get, shown before the check plans the real one.
    private(set) var previewOutputNames: [UUID: String] = [:]

    @ObservationIgnored private var continuation: CheckedContinuation<FileSigningOutcome, Never>?
    @ObservationIgnored private var cancelledByPerson = false
    @ObservationIgnored private let makeStore: @MainActor () -> SigningSessionStore
    @ObservationIgnored private let presenter: any FileSigningPresenting
    @ObservationIgnored private let notifier: (any FileSigningNotifying)?
    @ObservationIgnored private let history: SignedDocumentStore?
    /// Another signature (main window, browser, ZaKo) holds the card.
    @ObservationIgnored var externalSigningIsBusy: @MainActor () -> Bool = { false }
    @ObservationIgnored var openInApp: @MainActor ([URL]) -> Void = { AppDelegate.openFromFinder($0) }
    @ObservationIgnored var reveal: @MainActor ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }

    init(makeStore: @escaping @MainActor () -> SigningSessionStore,
         presenter: any FileSigningPresenting,
         notifier: (any FileSigningNotifying)? = nil,
         history: SignedDocumentStore? = nil) {
        self.makeStore = makeStore
        self.presenter = presenter
        self.notifier = notifier
        self.history = history
    }

    static let busyMessage = "Chevron7 práve podpisuje iný dokument. Skúste to znova po jeho dokončení."
    static let onlyPDFMessage = "Z Findera sa podpisuje iba PDF. Tento súbor otvorte v Chevron7."
    static let containerMessage = "Do kontajnera ASiC-E pridáte podpis po otvorení v Chevron7."
    static let noCardMessage = "Vložte kartu do čítačky a skúste znova."
    static let pinMessage = "Zadajte PIN karty."

    /// A request is open. A finished panel that only shows the summary is not busy: its
    /// job is already recorded and the card is free, so a new request replaces it.
    var isBusy: Bool { phase != .idle && phase != .finished }
    /// The card is in use: a cancellation now may come right after a signature.
    var isUsingCard: Bool { phase == .preparing || phase == .signing }

    // MARK: - What the panel shows

    var documents: [SigningSessionStore.SigningQueueItem] { store?.queue ?? [] }

    var selectedIdentity: SigningIdentityInfo? {
        store?.identities.first { $0.id == store?.selectedIdentityID }
    }

    /// The certificate the signature will carry: the checked one once the batch is ready.
    var certificateLabel: String? {
        if let snapshot = store?.batchSettingsSnapshot { return snapshot.identityLabel }
        guard let identity = selectedIdentity else { return nil }
        return identity.describesCertificate ? identity.label : (identity.cardKindLabel ?? identity.label)
    }

    /// Several real certificates on the card: the person picks one, as in the main window.
    var certificateChoices: [SigningIdentityInfo] {
        let identities = store?.identities ?? []
        return identities.filter(\.describesCertificate).count > 1 ? identities : []
    }

    var needsPIN: Bool { selectedIdentity?.requiresPIN == true }
    var asksForBOK: Bool { EIDKeyboardHandoff.applies(to: selectedIdentity) }

    var formatDescription: String {
        guard let store else { return "" }
        switch store.outputFormat {
        case .embeddedPAdES: return "PAdES, podpis priamo v PDF"
        case .attachedASIC:
            return store.batchASiCPackaging == .combined && documents.count > 1
                ? "ASiC-E, jeden spoločný kontajner" : "ASiC-E, kontajner ku každému PDF"
        }
    }

    var timestampDescription: String {
        guard let store else { return "" }
        guard store.addsQualifiedTimestamp(viaMobile: false) else { return "Bez časovej pečiatky" }
        return "Áno, \(store.timestampAuthority(for: store.outputFormat, documentCount: documents.count).name)"
    }

    var pdfaDescription: String {
        store?.convertToPDFA == true ? "Áno, pred podpisom (podpísané PDF zostanú bez zmeny)" : "Nie"
    }

    /// The remembered stamp needs a place chosen in the preview; from Finder there is none.
    var stampDescription: String? {
        guard let store, store.includeVisibleSignature, !store.batchTakesVisibleSignature else { return nil }
        return "Bez vizuálnej pečiatky: miesto pečiatky sa volí v náhľade dokumentu v Chevron7."
    }

    var outputDescription: String {
        guard let store else { return "" }
        let ext = store.outputFormat == .embeddedPAdES ? "pdf" : "asice"
        return "Nový súbor vedľa pôvodného, s názvom končiacim na _podpisane.\(ext). Nič sa neprepíše."
    }

    var batchItems: [SigningSessionStore.BatchItem] { store?.batchItems ?? [] }

    /// What the panel shows for one PDF, from the batch once it is checked.
    enum RowState: Equatable {
        case waiting
        case signing
        case signed
        case failed
        case notSigned
    }

    func rowState(for document: SigningSessionStore.SigningQueueItem) -> RowState {
        guard let item = batchItems.first(where: { $0.id == document.id }) else { return .waiting }
        switch item.state {
        case .pending: return .waiting
        case .signing: return .signing
        case .signed: return .signed
        case .failed: return .failed
        case .skipped, .cancelled: return .notSigned
        }
    }

    func batchItem(for document: SigningSessionStore.SigningQueueItem) -> SigningSessionStore.BatchItem? {
        batchItems.first { $0.id == document.id }
    }

    /// The output's name: the checked plan, the written file, or the preview before the check.
    func outputName(for document: SigningSessionStore.SigningQueueItem) -> String? {
        let item = batchItem(for: document)
        return item?.outputURL?.lastPathComponent ?? item?.plannedOutputLabel ?? previewOutputNames[document.id]
    }

    /// Documents done (signed or failed) out of all PDFs, for the progress bar.
    var progress: (done: Int, total: Int) {
        let items = batchItems
        let done = items.filter { $0.state == .signed || $0.state == .failed }.count
        return (done, max(documents.count, items.count))
    }

    /// The PDF the card is signing now.
    var currentDocumentName: String? {
        guard let index = store?.batchCurrentIndex, batchItems.indices.contains(index) else { return nil }
        return batchItems[index].displayName
    }

    /// The folder the PDFs come from, when they share one.
    var sourceFolderName: String? {
        let folders = Set(documents.map { $0.url.deletingLastPathComponent().standardizedFileURL })
        return folders.count == 1 ? folders.first?.lastPathComponent : nil
    }
    var failureDecision: SigningSessionStore.BatchFailureDecisionRequest? { store?.batchErrorDecisionRequest }

    /// The check found some PDFs unsignable while others can go ahead.
    var canSetAsideBlockedFiles: Bool {
        phase == .confirming && batchItems.contains { $0.state == .failed }
            && batchItems.contains { $0.state != .failed }
    }

    var primaryTitle: String {
        if store?.batchPhase == .ready { return "Podpísať" }
        guard let identity = selectedIdentity else { return "Podpísať" }
        return identity.requiresPIN && !identity.describesCertificate ? "Pokračovať" : "Podpísať"
    }

    var canConfirm: Bool {
        phase == .confirming && selectedIdentity != nil && !(needsPIN && pin.isEmpty)
            && !batchItems.contains { $0.state == .failed }
    }

    // MARK: - Flow

    /// Shows the panel and returns once the person finished or cancelled.
    func run(files: [URL]) async -> FileSigningOutcome {
        // The summary of the previous request gives way to the new one.
        if phase == .finished { dismiss(returnFocus: false) }
        guard phase == .idle else {
            return FileSigningOutcome(files: files.map { .init(source: $0, state: .notSigned, message: Self.busyMessage) },
                                      cancelled: false)
        }
        skipped = []
        setAside = []
        errorText = nil
        pin = ""
        cancelledByPerson = false
        reviewsResolvedCertificate = false
        resultWasNotified = false
        isStopping = false
        outcome = nil
        var pdfs: [URL] = []
        var seen = Set<URL>()
        for url in files where seen.insert(url.standardizedFileURL).inserted {
            if let reason = Self.skipReason(for: url) {
                skipped.append(.init(source: url, state: .skipped, message: reason))
            } else {
                pdfs.append(url)
            }
        }
        guard !pdfs.isEmpty else { return FileSigningOutcome(files: skipped, cancelled: false) }

        let store = makeStore()
        store.externalSigningIsBusy = { [weak self] in self?.externalSigningIsBusy() ?? true }
        store.middlewareInput = presenter.middlewareInput
        self.store = store
        // Busy before the first await, so a second request or a cancel sees this one.
        phase = .loadingCard
        await store.addDocuments(at: pdfs, selectLast: false)
        guard self.store === store, phase == .loadingCard else {
            // Cancelled while the files were read: no panel, nothing signed.
            return FileSigningOutcome(files: pdfs.map { .init(source: $0, state: .notSigned) } + skipped,
                                      cancelled: true)
        }
        previewOutputNames = Self.previewOutputNames(for: store)
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            presenter.show(coordinator: self)
            Task { await self.loadCard() }
        }
    }

    /// Reads which card is in the reader, without its PIN.
    func loadCard() async {
        guard let store, phase == .loadingCard || phase == .confirming else { return }
        phase = .loadingCard
        let identities = await store.signingProvider.availableIdentities()
        guard self.store === store, phase == .loadingCard else { return }
        store.applyReaderIdentities(identities)
        errorText = identities.isEmpty ? Self.noCardMessage : nil
        phase = .confirming
        FileSigningPrompt.log.notice("Finder signing ready to confirm, \(identities.count, privacy: .public) certificates")
    }

    func chooseCertificate(_ id: String) {
        guard phase == .confirming, let store else { return }
        store.chooseIdentity(id)
        reviewsResolvedCertificate = false
        // A ready batch names the certificate of its check; another one needs a new check.
        if store.batchPhase == .ready { store.cancelBatch() }
    }

    /// "Podpísať" or "Pokračovať": the person's confirmation. A card whose certificate is
    /// known signs at once; a card that still shows its placeholder is checked with the PIN
    /// first, and the panel names the certificate before the person confirms again.
    func confirm() async {
        guard phase == .confirming, let store else { return }
        errorText = nil
        if store.batchPhase == .ready, store.batchCanStart {
            await sign()
            return
        }
        guard let identity = selectedIdentity else {
            errorText = Self.noCardMessage
            return
        }
        guard !identity.requiresPIN || !pin.isEmpty else {
            errorText = Self.pinMessage
            return
        }
        guard !externalSigningIsBusy() else {
            errorText = Self.busyMessage
            return
        }
        let shownPlaceholder = !identity.describesCertificate && identity.requiresPIN
        store.signingPIN = pin
        phase = .preparing
        await store.prepareBatch(ids: store.queue.map(\.id))
        guard phase == .preparing, self.store === store else { return }
        if store.batchPhase == .ready, store.batchCanStart {
            if shownPlaceholder {
                reviewsResolvedCertificate = true
                phase = .confirming
                return
            }
            await sign()
            return
        }
        phase = .confirming
        errorText = Self.preflightMessage(store)
    }

    /// Leaves out the PDFs the check refused and checks the rest again, at the person's request.
    func setAsideBlockedFiles() async {
        guard canSetAsideBlockedFiles, let store else { return }
        let blocked = store.batchItems.filter { $0.state == .failed }
        // The ready batch holds the queue; it lets go before the files leave it.
        store.cancelBatch()
        for item in blocked {
            setAside.append(.init(source: item.url, state: .failed, message: item.errorMessage))
            store.removeQueueItem(item.id)
        }
        errorText = nil
        await confirm()
    }

    private func sign() async {
        guard let store else { return }
        phase = .signing
        await store.startBatch()
        guard self.store === store, phase == .signing else { return }
        recordHistory(store)
        // A stop that came too late to leave anything out (one container) stopped nothing.
        if store.batchPhase == .completed { cancelledByPerson = false }
        phase = .finished
        isStopping = false
        let result = makeOutcome()
        outcome = result
        // The job is answered and the card is free while the summary stays on screen.
        complete(with: result)
        // One document fully signed: the notification names it and the panel steps out
        // of the way. Several documents, a stop or a problem keep the summary open.
        let single = result.files.count == 1 && result.signed.count == 1
        if single, !result.cancelled, let notifier {
            let text = Self.notification(for: result)
            resultWasNotified = await notifier.notifyFilesSigned(title: text.title, body: text.body,
                                                                 outputs: result.signed.compactMap(\.output))
            if resultWasNotified, self.store === store, phase == .finished { finish() }
        }
    }

    func decide(_ decision: SigningSessionStore.BatchFailureDecision) {
        store?.decideBatchFailure(decision)
    }

    /// Zrušiť, Esc or the panel's close button. Before signing nothing is written and the
    /// panel closes. While the card signs, the batch stops after the document in hand:
    /// its signature is kept and the summary names what was and was not signed.
    func cancel() {
        guard phase != .idle else { return }
        if phase == .finished { finish(); return }
        cancelledByPerson = true
        if phase == .signing {
            isStopping = true
            store?.stopBatchAfterCurrent()
            return
        }
        store?.cancelBatch()
        let result = makeOutcome()
        complete(with: result)
        dismiss(returnFocus: true)
    }

    /// Hotovo, or the notification took over.
    func finish() {
        guard phase == .finished else { return }
        complete(with: outcome ?? makeOutcome())
        dismiss(returnFocus: true)
    }

    func revealOutputs() {
        let outputs = (outcome ?? makeOutcome()).signed.compactMap(\.output)
        guard !outputs.isEmpty else { return }
        reveal(outputs)
    }

    /// Hands the PDFs to the main window instead (review, stamp placement, phone).
    func openInChevron7() {
        guard phase == .confirming || phase == .loadingCard else { return }
        let urls = documents.map(\.url) + setAside.map(\.source)
        cancelledByPerson = true
        complete(with: makeOutcome())
        dismiss(returnFocus: false)
        openInApp(urls)
    }

    /// Answers the request once; the panel may stay to show the summary.
    private func complete(with result: FileSigningOutcome) {
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(returning: result)
    }

    private func dismiss(returnFocus: Bool) {
        presenter.hide(returnFocus: returnFocus)
        phase = .idle
        store = nil
        pin = ""
        outcome = nil
        isStopping = false
        previewOutputNames = [:]
    }

    // MARK: - Outcome

    func makeOutcome() -> FileSigningOutcome {
        var files: [FileSigningOutcome.File] = []
        let items = Dictionary(uniqueKeysWithValues: batchItems.map { ($0.id, $0) })
        for document in documents {
            guard let item = items[document.id] else {
                files.append(.init(source: document.url, state: .notSigned))
                continue
            }
            switch item.state {
            case .signed:
                files.append(.init(source: item.url, state: .signed, output: item.outputURL))
            case .failed:
                files.append(.init(source: item.url, state: phase == .signing || phase == .finished ? .failed : .notSigned,
                                   message: item.errorMessage))
            case .pending, .signing, .skipped, .cancelled:
                files.append(.init(source: item.url, state: .notSigned))
            }
        }
        return FileSigningOutcome(files: files + setAside + skipped, cancelled: cancelledByPerson)
    }

    private func recordHistory(_ store: SigningSessionStore) {
        guard let history, let snapshot = store.batchSettingsSnapshot else { return }
        let timestamped = snapshot.includeQualifiedTimestamp
        let level = snapshot.outputFormat == .embeddedPAdES
            ? (timestamped ? "PAdES_BASELINE_T" : "PAdES_BASELINE_B")
            : (timestamped ? "XAdES_BASELINE_T" : "XAdES_BASELINE_B")
        var recorded = Set<URL>()
        for item in store.batchItems where item.state == .signed {
            guard let output = item.outputURL, recorded.insert(output).inserted else { continue }
            history.record(displayName: output.lastPathComponent, origin: .app, method: .card,
                           signatureLevel: level, signedBy: snapshot.identityLabel, url: output)
        }
    }

    // MARK: - Texts

    /// Names the outputs would get next to their sources, without reserving anything.
    /// A folder Chevron7 cannot write to gets no preview: the check names the real place.
    static func previewOutputNames(for store: SigningSessionStore) -> [UUID: String] {
        let ext = store.outputFormat == .embeddedPAdES ? "pdf" : "asice"
        if store.outputFormat == .attachedASIC, store.batchASiCPackaging == .combined, store.queue.count > 1 {
            return [:]
        }
        var names: [UUID: String] = [:]
        var occupied = Set<URL>()
        for document in store.queue {
            let folder = document.url.deletingLastPathComponent()
            guard FileManager.default.isWritableFile(atPath: folder.path),
                  let planned = try? store.outputService.previewUniqueSibling(
                    for: document.url, in: folder, stemSuffix: "_podpisane", outputExtension: ext,
                    occupiedURLs: occupied) else { continue }
            occupied.insert(planned.standardizedFileURL)
            names[document.id] = planned.lastPathComponent
        }
        return names
    }

    static func skipReason(for url: URL) -> String? {
        if ExistingSignatureGuard.hasContainerExtension(url.lastPathComponent) { return containerMessage }
        return url.pathExtension.lowercased() == "pdf" ? nil : onlyPDFMessage
    }

    /// The check's own words, or the card's when the PIN or the card failed.
    private static func preflightMessage(_ store: SigningSessionStore) -> String {
        let fallback = store.lastError ?? "Dokumenty sa nepodarilo pripraviť na podpis."
        if fallback.contains("PIN") || fallback.contains("certifikát"),
           let card = (store.signingProvider as? EngineBridgeSigningProvider)?.lastResolveError {
            return card
        }
        return fallback
    }

    static func notification(for outcome: FileSigningOutcome) -> (title: String, body: String) {
        let outputs = outcome.signed.compactMap(\.output)
        let unique = Array(Set(outputs)).sorted { $0.path < $1.path }
        let title = outcome.signed.count == 1 ? "Dokument je podpísaný" : "Podpísané dokumenty: \(outcome.signed.count)"
        let names = unique.prefix(3).map(\.lastPathComponent).joined(separator: ", ")
        let more = unique.count > 3 ? " a ďalšie (\(unique.count - 3))" : ""
        let folders = Set(unique.map { $0.deletingLastPathComponent().path })
        let place = folders.count == 1 ? " v priečinku \(unique[0].deletingLastPathComponent().lastPathComponent)" : ""
        return (title, "\(names)\(more)\(place)")
    }
}
