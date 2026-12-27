// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI
import PDFKit
import Chevron7Kit
import UniformTypeIdentifiers
import AppKit

struct SigningFlowView: View {
    @Bindable var store: SigningSessionStore
    let openFiles: () -> Void
    var assistantTip: Binding<Bool> = .constant(false)
    var missingDriver: MissingDriverAdvice?
    @State private var isTargeted = false

    var body: some View {
        stepContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaPadding(.top)
            .chevronWorkspace()
            .contentShape(Rectangle())
            .disabled(store.isLoadingDrop)
            .overlay {
                if isTargeted { targetedOverlay }
                if store.isLoadingDrop {
                    ProgressView("Načítavam dokumenty…")
                        .padding()
                        .chevronWorkspace()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                }
            }
            .onDrop(of: DroppedFileURL.supportedTypes, isTargeted: $isTargeted) { providers in
                guard !providers.isEmpty, store.canOpenDocuments else { return false }
                store.isLoadingDrop = true
                DroppedFileURL.loadSelection(providers) { urls in
                    Task { @MainActor in
                        store.isLoadingDrop = false
                        guard let urls else {
                            store.failImport("Nepodarilo sa načítať všetky súbory. Vyberte ich znova.")
                            return
                        }
                        await store.openDocuments(urls)
                    }
                }
                return true
            }
            .task { await store.refreshIdentities() }
    }

    private var targetedOverlay: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(12)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var stepContent: some View {
        if store.batchPhase != .idle || !store.batchItems.isEmpty {
            SigningBatchView(store: store)
        } else {
            switch store.step {
            case .intake:
                SigningIntakeView(store: store, openFiles: openFiles, isTargeted: isTargeted,
                                  assistantTip: assistantTip)
            case .prepare:
                SigningPrepareView(store: store, missingDriver: missingDriver)
            case .done:
                SigningDoneView(store: store)
            }
        }
    }
}

// MARK: - Step 1: Intake View
struct SigningIntakeView: View {
    let store: SigningSessionStore
    let openFiles: () -> Void
    let isTargeted: Bool
    var assistantTip: Binding<Bool> = .constant(false)

    private var isDemoProvider: Bool {
        store.signingProvider is DemoSigningProvider
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                SigningIntakeMark(isTargeted: isTargeted)

                VStack(spacing: 8) {
                    Text("Potiahnite sem dokumenty")
                        .font(.title.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Viac PDF otvoríte ako dávku.\nKontajner ASiC-E otvorte samostatne.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }

                sources

                Text("Podporované obrázky · JPEG, PNG, TIFF a HEIC")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if isDemoProvider {
                    Label("V demo režime vznikne iba skúšobný podpis.", systemImage: "info.circle")
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .inspectorCard(cornerRadius: 10, padding: 0)
                }

                if let error = store.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .padding(8)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                } else if assistantTip.wrappedValue {
                    HStack(spacing: 12) {
                        AssistantSetupLink(reminder: true)
                        Button {
                            assistantTip.wrappedValue = false
                        } label: {
                            Image(systemName: "xmark")
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Skryť tip o pluginoch")
                        .help("Skryť tip. Návod zostane v Nastaveniach v časti Asistenti AI.")
                    }
                    .inspectorCard()
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
    }

    var sources: some View {
        HStack(spacing: 12) {
            Button(action: openFiles) {
                HStack(spacing: 12) {
                    Label("Vybrať súbory…", systemImage: "folder")
                    Text("⌘O")
                        .font(.callout)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            ContinuityCameraButton(title: "Naskenovať iPhonom…") { pdf in
                Task { await store.importScan(pdfData: pdf) }
            }
            .controlSize(.large)
            .fixedSize()
            .disabled(!store.canOpenDocuments)
        }
    }
}

// MARK: - Step 2: Prepare & Settings View
enum SigningOutputFormatPresentation: CaseIterable, Identifiable {
    case embeddedPAdES
    case attachedASIC

    var id: String { format.rawValue }

    var format: SigningOutputFormat {
        switch self {
        case .embeddedPAdES:
            .embeddedPAdES
        case .attachedASIC:
            .attachedASIC
        }
    }

    var label: String {
        switch self {
        case .embeddedPAdES:
            "PAdES"
        case .attachedASIC:
            "ASiC-E / XAdES"
        }
    }

    var explanation: String {
        switch self {
        case .embeddedPAdES:
            "PAdES vloží podpis priamo do PDF dokumentu."
        case .attachedASIC:
            "ASiC-E / XAdES vytvorí kontajner s podpísaným PDF dokumentom."
        }
    }
}


/// Asks for the card's PIN when "Podpísať KEP" was pressed without one, then signs.
struct SigningPINSheet: View {
    @Bindable var store: SigningSessionStore
    @State private var pin = ""
    @FocusState private var pinFocused: Bool

    private var certificateLabel: String? {
        store.identities.first(where: { $0.id == store.selectedIdentityID })?.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Zadajte PIN karty", systemImage: "lock.shield")
                .labelStyle(ChevronSectionLabelStyle())
            if let certificateLabel {
                Text("Certifikát: \(certificateLabel)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            SecureField("PIN karty", text: $pin, prompt: Text("PIN karty"))
                .textFieldStyle(.roundedBorder)
                .focused($pinFocused)
                .onSubmit(confirm)
            Text("PIN sa použije len na tento podpis a neukladá sa.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Zrušiť", role: .cancel) { store.isAskingForSigningPIN = false }
                    .keyboardShortcut(.cancelAction)
                Button("Podpísať", action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(pin.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .chevronWorkspace()
        .onAppear { pinFocused = true }
    }

    private func confirm() {
        guard !pin.isEmpty else { return }
        store.signingPIN = pin
        store.isAskingForSigningPIN = false
        Task { await store.sign() }
    }
}

struct SigningPrepareView: View {
    @Bindable var store: SigningSessionStore
    var missingDriver: MissingDriverAdvice?
    @State private var showsNearbyOptions = false
    @State private var addsSignature = false
    @State private var barWidth: CGFloat = 0
    @AppStorage(VisualSignatureHint.seenKey) private var hintSeen = false
    /// Per window. The store is shared, and a second window must not open or close this request.
    @State private var requestsClientSignature = false
    @State private var customTSADraft = ""
    @State private var visualState: SignaturePlacementState?
    @FocusState private var signingPINFocused: Bool
    @State private var bridgePlacement: VisibleSignaturePlacement?
    @State private var isInspectorPresented = true
    @State private var isChoosingAuthorizationClause = false

    var body: some View {
        VStack(spacing: 0) {
            previewColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let readiness, !readinessFitsTheBar {
                SigningReadinessLabel(readiness: readiness)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
            StickyActionBar {
                Button {
                    store.reset()
                    store.step = .intake
                } label: {
                    Label("Iný dokument", systemImage: "chevron.left")
                }
                .controlSize(.large)
                .disabled(store.isSigning)

                Spacer(minLength: 8)

                if let readiness, readinessFitsTheBar {
                    SigningReadinessLabel(readiness: readiness)
                        .frame(maxWidth: 380, alignment: .trailing)
                        .layoutPriority(-1)
                }
                if let id = store.unconfirmedDocumentID {
                    Button("Výsledok podpisu som overil") { store.confirmSignatureReview(for: id) }
                        .controlSize(.large)
                        .help("Sprístupní nový podpis. Dokument sa tým nepodpíše.")
                } else {
                    mobileSignButton
                    signButton
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        }
        .onChange(of: readiness) { _, now in
            if case .failed(let text) = now { AccessibilityNotification.Announcement(text).post() }
        }
        .inspector(isPresented: $isInspectorPresented) {
            signingInspector
                .inspectorColumnWidth(min: 300, ideal: MacOS27Layout.inspectorIdealWidth, max: 480)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    store.reset()
                    store.step = .intake
                } label: {
                    Label("Iný dokument", systemImage: "chevron.left")
                }
                .help("Vybrať iný dokument na podpísanie")
                .disabled(store.isSigning)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isInspectorPresented.toggle()
                } label: {
                    Label("Nastavenia podpisu", systemImage: "sidebar.trailing")
                }
                .help("Zobraziť alebo skryť nastavenia podpisu")
            }
        }
        .sheet(isPresented: $store.isAskingForSigningPIN) {
            SigningPINSheet(store: store)
        }
        .modifier(UnsignedCopyAction(store: store))
        .sheet(isPresented: $addsSignature) {
            if let mark { VisualSignatureSheet(state: mark, inserted: markInserted) }
        }
        .onReceive(NotificationCenter.default.publisher(for: SignatureAssetStore.libraryChanged)) { _ in
            mark?.refreshAssets()
        }
        .onChange(of: store.takesVisualMark, initial: true) { _, takes in
            if takes, !hintSeen { hintSeen = true }
        }
        .focusedSceneValue(\.requestClientSignature, store.canSignRemotely ? { requestsClientSignature = true } : nil)
        .sheet(isPresented: $showsNearbyOptions) {
            NearbySigningSheet(store: store).interactiveDismissDisabled()
        }
        .sheet(isPresented: $requestsClientSignature) {
            if let services = ClientSigningServices.bundled {
                ClientSigningSheet(store: store, services: services).interactiveDismissDisabled()
            }
        }
        .sheet(isPresented: Bindable(store.mobileSigning).isPresented) {
            if let session = store.mobileSigning.session {
                MobileSigningSheet(session: session) { store.mobileSigning.cancel() }
                    .interactiveDismissDisabled()
            }
        }
        .sheet(isPresented: Bindable(store.mobileSigning).isEidentitaPresented) {
            if let session = store.mobileSigning.eidentitaSession {
                EidentitaSigningSheet(session: session) { store.mobileSigning.cancelEidentita() }
                    .interactiveDismissDisabled()
            }
        }
        .task(id: store.documentGeneration) {
            setupVisualComposition()
        }
        .task(id: "\(store.signingPIN)|\(store.takesVisualMark)") {
            guard store.takesVisualMark,
                  !store.signingProviderIsDemo,
                  !store.hasResolvedCertificate,
                  !store.signingPIN.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await resolveCertificateForPreview(blursPINField: false)
        }
        .onChange(of: bridgePlacement) { _, newValue in
            syncPlacementToStore(newValue)
        }
        .onChange(of: visualState?.placement) { _, newValue in
            if let newValue, newValue != bridgePlacement {
                bridgePlacement = newValue
            }
        }
        .onChange(of: visualState?.artwork) { old, artwork in
            store.visualMarkArtwork = artwork
            if artwork != nil {
                syncPlacementToStore(visualState?.placement)
            } else if old != nil {
                bridgePlacement = nil
                store.visualPlacement = nil
                store.includeVisibleSignature = false
            }
        }
        .onChange(of: visualState?.layout) { _, layout in
            store.visualSignatureLayout = layout ?? .compact
        }
        .onChange(of: store.bakedVisualStampIsBlocked, initial: true) { _, blocked in
            if blocked { store.applySourceConstraint { store.includeVisibleSignature = false } }
        }
        .onChange(of: store.includeVisibleSignature) { _, enabled in
            guard let visualState else { return }
            if enabled {
                visualState.setEnabled(true)
                if bridgePlacement == nil {
                    bridgePlacement = visualState.placement
                }
            } else {
                bridgePlacement = nil
                store.visualPlacement = nil
            }
        }
        .onAppear {
            focusPINFieldIfNeeded(for: store.selectedIdentityID)
        }
        .onChange(of: store.identities) { _, _ in
            refreshVisualCardContent()
            enableVisualCompositionIfReady()
        }
        .onChange(of: store.selectedIdentityID) { _, newID in
            refreshVisualCardContent()
            focusPINFieldIfNeeded(for: newID)
        }
        .onChange(of: store.certificateLoadError) { _, _ in
            refreshVisualCardContent()
        }
        .onChange(of: store.isResolvingCertificate) { _, _ in
            refreshVisualCardContent()
        }
    }

    private func refreshVisualCardContent() {
        guard let visualState else { return }
        let identity = store.identities.first(where: { $0.id == store.selectedIdentityID })
        guard store.hasResolvedCertificate, let identity else {
            if let error = store.certificateLoadError {
                visualState.setContent(signerName: "Certifikát sa nenačítal", qualification: error)
            } else if store.isResolvingCertificate {
                visualState.setContent(signerName: "Načítavam certifikát…", qualification: nil)
            } else if store.isMobileSigningAvailable {
                // Without a PIN the card is unknown; mobile signing never needs one, so show the
                // neutral content that both paths can honour.
                visualState.setContent(
                    signerName: store.displayName(),
                    qualification: SigningSessionStore.qualifiedSignatureLabel,
                    timestampAuthorityName: store.includeQualifiedTimestamp ? store.timestampAuthority(for: store.outputFormat).name : nil)
            } else {
                visualState.setContent(
                    signerName: "Podpisový certifikát",
                    qualification: store.selectedCardAsksForBOK
                        ? "Načítajte certifikáty pre náhľad" : "Zadajte PIN pre náhľad")
            }
            return
        }
        visualState.setContent(
            signerName: identity.label,
            certificateName: identity.label,
            qualification: identity.isQualified
                ? "Kvalifikovaný elektronický podpis"
                : "Nekvalifikovaný certifikát",
            timestampAuthorityName: store.addsQualifiedTimestamp(viaMobile: false) ? store.timestampAuthority(for: store.outputFormat).name : nil
        )
    }

    /// The mark of the document on the screen. Right after a switch in the queue the state
    /// still belongs to the previous one.
    private var mark: SignaturePlacementState? {
        visualState?.document === store.document ? visualState : nil
    }

    private var readiness: SigningReadiness? { SigningReadiness(store: store, missingDriver: missingDriver) }
    private var readinessFitsTheBar: Bool { barWidth >= 760 }

    private func insertMark() {
        guard let mark else { return }
        if mark.insertLast() { markInserted() } else { addsSignature = true }
    }

    private func markInserted() {
        store.includeVisibleSignature = true
        syncPlacementToStore(mark?.placement)
        bridgePlacement = mark?.placement
        guard let page = mark?.placement?.pageIndex else { return }
        AccessibilityNotification.Announcement("Vizuálny podpis je vložený na strane \(page + 1).").post()
    }

    private func removeMark() {
        store.includeVisibleSignature = false
        mark?.setEnabled(false)
        AccessibilityNotification.Announcement("Vizuálny podpis je odobratý zo strany.").post()
    }

    private func setupVisualComposition() {
        guard let document = store.document else { return }
        let state = SignaturePlacementState(document: document)
        visualState = state
        refreshVisualCardContent()
        store.visualSignatureLayout = state.layout
        store.visualMarkArtwork = state.artwork
        bridgePlacement = nil
        if store.includeVisibleSignature {
            state.setEnabled(true)
            bridgePlacement = state.placement
            syncPlacementToStore(state.placement)
        }
    }

    private func enableVisualCompositionIfReady() {
        guard store.includeVisibleSignature,
              let visualState,
              bridgePlacement == nil else { return }
        visualState.setEnabled(true)
        bridgePlacement = visualState.placement
    }

    private func syncPlacementToStore(_ placement: VisibleSignaturePlacement?) {
        guard let placement else { return }
        visualState?.update(placement: placement)
        store.visualPlacement = placement
        store.visualPlacementPageCount = store.document?.pageCount
        store.signaturePage = min(max(placement.pageIndex, 0), max(store.analysis.totalPages - 1, 0))
        if let page = store.document?.page(at: store.signaturePage) {
            let cropBox = page.bounds(for: .cropBox)
            guard cropBox.width > 0, cropBox.height > 0 else { return }
            store.signatureRect = PDFCoordinateConverter().displayedRect(
                placement.pageRect, cropBox: cropBox, pageRotation: page.rotation)
        }
        store.visualMarkArtwork = visualState?.artwork
        store.visualSignatureLayout = visualState?.layout ?? store.visualSignatureLayout
    }

    private var previewColumn: some View {
        VStack(spacing: 10) {
            if let banner = SignatureBannerModel.make(from: store.existingSignatureState) {
                SignatureBanner(model: banner,
                                onRevalidate: { Task { await store.revalidateExistingSignatures() } },
                                revalidateDisabled: store.isSigning)
            }
            ZStack(alignment: .topLeading) {
                if let document = store.document {
                    // One view with and without the mark, so the page stays where the person left it.
                    PDFPreviewView(
                        document: document,
                        placement: Binding(
                            get: { store.includeVisibleSignature && mark != nil ? bridgePlacement : nil },
                            set: { if !store.isSigning { bridgePlacement = $0 } }
                        ),
                        cardPreview: mark?.cardPreview,
                        revealRequest: mark?.revealRequest ?? 0
                    )
                }
            }
            .glassCard(cornerRadius: 12, padding: 6)

            if let status = VisualSignatureStatus(store: store, state: mark) {
                if VisualSignatureHint.isDue(seen: hintSeen, status: status, store: store) {
                    VisualSignatureHint { hintSeen = true }
                }
                VisualSignatureRow(status: status, insert: insertMark, remove: removeMark, show: { mark?.reveal() }) {
                    if let mark {
                        VisualSignatureEditor(state: mark) { addsSignature = true }
                    }
                }
                .disabled(store.isSigning)
            }
        }
        .padding(14)
    }

    private var tokenStatusLine: some View {
        Group {
            if store.identities.isEmpty {
                Label("Vložte do čítačky eID alebo advokátsky preukaz SAK.", systemImage: "creditcard")
                    .font(.caption)
                    .chevronDetail()
            } else {
                Label("Karta je pripojená a aktívna.", systemImage: "creditcard.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
    }

    /// SAK authorization (uznesenie P SAK č. 20/6/2026, čl. 8 písm. b): the register's clause
    /// joins the client's container and the advocate's signature with QTS covers both.
    private var authorizationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Autorizácia SAK", systemImage: "checkmark.seal")
                .labelStyle(ChevronSectionLabelStyle())
            Text("Register autorizácií vygeneruje doložku k PDF, ktoré klient podpísal. Nahrajte doň PDF uložené z tohto kontajnera, pretože portál ho pred podpisom mohol zmeniť.")
                .font(.caption2)
                .chevronDetail()
                .fixedSize(horizontal: false, vertical: true)
            let pdfs = store.signedPDFsInContainer()
            if pdfs.count > 1 {
                Menu("Uložiť PDF z kontajnera", systemImage: "square.and.arrow.down") {
                    ForEach(pdfs.indices, id: \.self) { index in
                        Button(pdfs[index].name + "…") { saveSignedPDF(pdfs[index]) }
                    }
                }
                .fixedSize()
                .disabled(store.isSigning)
            } else {
                Button("Uložiť PDF z kontajnera…", systemImage: "square.and.arrow.down") {
                    if let pdf = pdfs.first {
                        saveSignedPDF(pdf)
                    } else {
                        store.lastError = "V kontajneri sa nenašlo PDF."
                    }
                }
                .disabled(store.isSigning)
            }
            Divider().opacity(0.5)
            if let clause = store.authorizationClause {
                VStack(alignment: .leading, spacing: 4) {
                    Label(clause.fileName, systemImage: "doc.badge.plus")
                        .font(.callout)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text("SHA-256 \(clause.sha256Hex)")
                        .font(.caption2.monospaced())
                        .chevronDetail()
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Váš podpis pokryje dokument aj doložku a dostane časovú pečiatku autority z Nastavení, ktorá musí byť kvalifikovaná. Výsledok nahrajte do registra v deň autorizácie.")
                        .font(.caption2)
                        .chevronDetail()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Odstrániť doložku", systemImage: "minus.circle", role: .destructive) {
                    store.removeAuthorizationClause()
                }
                .disabled(store.isSigning)
            } else {
                Button("Pridať doložku autorizácie…", systemImage: "doc.badge.plus") {
                    isChoosingAuthorizationClause = true
                }
                .disabled(store.isSigning)
            }
        }
        .inspectorCard(cornerRadius: 12, padding: 12)
        .fileImporter(isPresented: $isChoosingAuthorizationClause, allowedContentTypes: [.pdf]) { result in
            if case let .success(url) = result {
                store.addAuthorizationClause(from: url)
            }
        }
    }

    private func saveSignedPDF(_ pdf: AuthorizationContainer.Entry) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (pdf.name as NSString).lastPathComponent
        panel.directoryURL = store.sourceURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try pdf.data.write(to: url, options: [.atomic])
            DocumentLibrary.noteOwn(url)
        } catch {
            store.lastError = "PDF sa nepodarilo uložiť: \(error.localizedDescription)"
        }
    }

    /// How the chosen format treats the signatures the document already has.
    private var existingSignatureFormatNote: String? {
        switch (store.sourceSignatureKind, store.outputFormat) {
        case (.asicContainer, _) where store.authorizationClause != nil:
            "Doložka sa pridá do kontajnera a váš podpis pokryje dokument aj doložku. Podpisy klienta zostanú bez zmeny."
        case (.asicContainer, _):
            "Podpis sa pridá do tohto kontajnera ASiC-E popri existujúcich podpisoch."
        case (.signedPDF, .embeddedPAdES):
            "Podpis sa pridá do PDF popri existujúcich podpisoch."
        case (.signedPDF, .attachedASIC):
            "Podpísané PDF sa vloží do nového kontajnera bez zmeny; jeho podpisy zostanú v PDF."
        case (.unsignedPDF, _):
            nil
        }
    }

    private var selectedOutputFormatPresentation: SigningOutputFormatPresentation {
        switch store.outputFormat {
        case .embeddedPAdES:
            .embeddedPAdES
        case .attachedASIC:
            .attachedASIC
        }
    }
    /// The store hands the keyboard to an eID's BOK window itself (`EIDKeyboardHandoff`),
    /// which works only while this app stays active, so nothing here deactivates it.
    @MainActor
    private func resolveCertificateForPreview(
        force: Bool = false,
        blursPINField: Bool = true
    ) async {
        if blursPINField {
            signingPINFocused = false
        }
        await store.resolveCertificateForPreview(force: force)
    }

    @ViewBuilder
    private var certificateLoadStatus: some View {
        if store.isResolvingCertificate {
            ProgressView("Načítavam certifikát pre náhľad…")
                .font(.caption2)
        }
        if let error = store.certificateLoadError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(.orange)
        }
    }

    /// An eID takes its BOK in the eID client's window and shows no PIN field at all.
    private func focusPINFieldIfNeeded(for identityID: String?) {
        guard let selected = store.identities.first(where: { $0.id == identityID }),
              selected.requiresPIN, store.signingPIN.isEmpty else { return }
        signingPINFocused = true
    }


    var signingInspector: some View {
        ScrollView {
            settingsContent
                .padding(16)
        }
        .safeAreaPadding(.top)
        .chevronWorkspace()
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Section 1: Podpisový certifikát & PIN
            VStack(alignment: .leading, spacing: 12) {
                Label("Podpisový certifikát", systemImage: "person.text.rectangle")
                    .labelStyle(ChevronSectionLabelStyle())

                tokenStatusLine

                if !store.identities.isEmpty {
                    if store.signingProvider is DemoSigningProvider {
                        Label("DEMO režim: podpis nie je právne záväzný.", systemImage: "info.circle")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }

                    ForEach(store.identities) { identity in
                        IdentityRow(
                            identity: identity,
                            isSelected: store.selectedIdentityID == identity.id,
                            onSelect: { store.chooseIdentity(identity.id) }
                        )
                    }

                    if let selected = store.identities.first(where: { $0.id == store.selectedIdentityID }),
                       selected.requiresPIN {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                SecureField("Zadajte PIN karty", text: $store.signingPIN)
                                    .textFieldStyle(.roundedBorder)
                                    .focused($signingPINFocused)
                                    .onSubmit {
                                        Task {
                                            await resolveCertificateForPreview(
                                                force: true,
                                                blursPINField: true)
                                        }
                                    }

                                Button {
                                    Task {
                                        await resolveCertificateForPreview(
                                            force: true,
                                            blursPINField: true)
                                    }
                                } label: {
                                    Label("Načítať certifikáty", systemImage: "arrow.clockwise")
                                }
                                .controlSize(.small)
                                .disabled(store.signingPIN.isEmpty || store.isResolvingCertificate)
                                .help("Načítať certifikáty z vloženej karty")
                            }

                            Text("PIN sa používa iba na túto operáciu a neukladá sa.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)

                            certificateLoadStatus
                        }
                        .padding(.top, 4)
                    } else if store.selectedCardAsksForBOK, !store.signingProviderIsDemo {
                        // An eID takes its BOK in the eID client's window: no PIN field here.
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                Task {
                                    await resolveCertificateForPreview(force: true)
                                }
                            } label: {
                                Label("Načítať certifikáty", systemImage: "arrow.clockwise")
                            }
                            .controlSize(.small)
                            .disabled(store.isResolvingCertificate || store.isSigning)
                            .help("Načítať certifikáty z vloženej karty")

                            Text("BOK zadáte v okne eID klienta.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)

                            certificateLoadStatus
                        }
                        .padding(.top, 4)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .inspectorCard(cornerRadius: 12, padding: 12)

            // Section 2: Parametre výstupu & TSA
            VStack(alignment: .leading, spacing: 12) {
                Label("Parametre podpisu", systemImage: "slider.horizontal.3")
                    .labelStyle(ChevronSectionLabelStyle())

                VStack(alignment: .leading, spacing: 4) {
                    Text("Formát výstupu")
                        .font(.caption.weight(.semibold))
                        .chevronDetail()

                    HStack(spacing: 8) {
                        ForEach(SigningOutputFormatPresentation.allCases) { presentation in
                            let isSelected = store.outputFormat == presentation.format
                            Button {
                                store.outputFormat = presentation.format
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(presentation.label)
                                        .font(.callout.weight(isSelected ? .semibold : .medium))
                                    Text(presentation.format == .embeddedPAdES
                                         ? "Priamo v PDF"
                                         : "Kontajner s XAdES")
                                        .font(.caption2)
                                        .chevronDetail()
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    isSelected
                                        ? Color.accentColor.opacity(0.12)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            isSelected
                                                ? Color.accentColor.opacity(0.55)
                                                : Color.primary.opacity(0.12),
                                            lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(store.sourceSignatureKind == .asicContainer
                                      && presentation.format == .embeddedPAdES)
                            .accessibilityLabel("Formát výstupu \(presentation.label)")
                            .accessibilityValue(isSelected ? "Vybraný" : "Nevybraný")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    Text(selectedOutputFormatPresentation.explanation)
                        .font(.caption2)
                        .chevronDetail()

                    if let note = existingSignatureFormatNote {
                        Text(note)
                            .font(.caption2)
                            .chevronDetail()
                    }
                    if NearbyVerification.isAvailable, let refusal = store.nearbyRefusal {
                        Text(refusal)
                            .font(.caption2)
                            .chevronDetail()
                    }
                }

                Divider().opacity(0.5)

                Toggle(isOn: $store.qualifiedTimestampSwitchIsOn) {
                    Label("Kvalifikovaná časová pečiatka (QTS)", systemImage: "clock.badge.checkmark")
                        .font(.callout)
                }
                .disabled(store.qualifiedTimestampIsLocked)

                if let note = store.qualifiedTimestampNote {
                    Text(note)
                        .font(.caption2)
                        .chevronDetail()
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let note = store.qualifiedTimestampContentNote {
                    Text(note)
                        .font(.caption2)
                        .chevronDetail()
                        .fixedSize(horizontal: false, vertical: true)
                }

                if store.showsTimestampAuthorityPicker {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("", selection: $store.selectedTSAURL) {
                            ForEach(store.settings.availableTSAServers) { server in
                                Text(server.name).tag(server.url)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        if let warning = store.timestampAuthorityWarning {
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let note = store.timestampAuthoritySubstitutionNote {
                            Label(note, systemImage: "info.circle")
                                .font(.caption2)
                                .chevronDetail()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let note = store.selectedAuthorityQualificationNote {
                            Label(note.text, systemImage: note.isWarning ? "exclamationmark.triangle.fill" : "checkmark.seal")
                                .font(.caption2)
                                .foregroundStyle(note.isWarning ? Color.orange : Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.leading, 8)
                }

                Divider().opacity(0.5)

                Toggle(isOn: $store.convertToPDFA) {
                    Label("Konvertovať do PDF/A pred podpisom", systemImage: "doc.badge.arrow.up")
                        .font(.callout)
                }
                .disabled(store.preservesSourceBytes)
                if store.preservesSourceBytes {
                    Text("Podpísaný dokument sa do PDF/A nekonvertuje: konverzia by zrušila jeho existujúce podpisy.")
                        .font(.caption2)
                        .chevronDetail()
                }
            }
            .inspectorCard(cornerRadius: 12, padding: 12)

            if store.sourceSignatureKind == .asicContainer {
                authorizationCard
            }
        }
    }

    @ViewBuilder
    private var signButton: some View {
        AsyncActionButton(
            phase: AsyncActionPhase.derive(
                isSigning: store.isSigning, lastError: store.lastError, canSign: store.canSign),
            title: store.existingSignatures.isEmpty ? "Podpísať KEP" : "Pridať podpis",
            loadingText: store.statusText.isEmpty ? nil : store.statusText
        ) {
            signingPINFocused = false
            Task { await store.sign() }
        }
        // Eligibility stays independent of the visual error phase: an error remains
        // visible even while the button is disabled.
        .disabled(!store.canSign)
    }

    @ViewBuilder
    private var mobileSignButton: some View {
        if store.isMobileSigningAvailable {
            MobileSignButton(store: store) { showsNearbyOptions = true } requestClient: {
                requestsClientSignature = true
            }
        }
    }
}

/// With Chevron7 for iPhone in the build, one click goes to the user's own iPhone and the
/// arrow keeps the QR apps. Otherwise, and for documents the iPhone cannot take, it is a menu.
struct MobileSignButton: View {
    let store: SigningSessionStore
    var nearbyAvailable = NearbyVerification.isAvailable
    var clientAvailable = ClientSigningServices.bundled != nil
    let openNearby: () -> Void
    var requestClient: () -> Void = {}

    private var prefersNearby: Bool { store.preferredMobileMethod(nearbyAvailable: nearbyAvailable) == .chevron7 }

    var body: some View {
        // The choice wraps the whole control: a split button measures its label on its own and
        // always took the short title.
        ViewThatFits(in: .horizontal) {
            button(prefersNearby ? "Podpísať na iPhone" : "Podpísať mobilom").fixedSize()
            button(prefersNearby ? "iPhone" : "Mobilom")
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(!(prefersNearby ? store.canSignNearby : store.canSignViaMobile))
        .help(help)
    }

    @ViewBuilder private func button(_ title: String) -> some View {
        if prefersNearby {
            Menu { choices } label: { label(title) } primaryAction: { openNearby() }
                .accessibilityLabel("Podpísať na iPhone")
        } else {
            Menu { choices } label: { label(title) }
                .accessibilityLabel("Podpísať mobilom")
        }
    }

    /// Internal for the snapshot test, a closed menu does not draw its items.
    @ViewBuilder var choices: some View {
        if nearbyAvailable {
            Section(prefersNearby ? "Odporúčané" : "PDF alebo podpísaný .asice do 32 MB") {
                Button("Chevron7 na iPhone", systemImage: "laptopcomputer.and.iphone", action: openNearby)
                    .disabled(!store.canSignNearby)
            }
            if clientAvailable {
                Section("Podpis inej osoby") {
                    Button("Požiadať klienta o podpis…", systemImage: "person.badge.shield.checkmark", action: requestClient)
                        .disabled(!store.canSignRemotely)
                }
            }
            Section("Cez QR kód") { otherApps }
        } else {
            otherApps
        }
        // Announced only. The working request needs a build with CHEVRON7_CLIENT_SIGNING.
        if Self.announcesClientSigning(clientAvailable: clientAvailable) {
            Section("Už čoskoro") {
                Button("Podpis klienta na diaľku", systemImage: "person.badge.clock") {}
                    .disabled(true)
            }
        }
    }

    static func announcesClientSigning(clientAvailable: Bool) -> Bool { !clientAvailable }

    @ViewBuilder private var otherApps: some View {
        Group {
            Button("Autogram v mobile") {
                Task { await store.sign(viaMobile: true, mobileMethod: .autogramMobile) }
            }
            Button("eIdentita (štátna aplikácia)") {
                Task { await store.sign(viaMobile: true, mobileMethod: .eidentita) }
            }
        }
        .disabled(!store.canSignViaMobile)
    }

    private func label(_ title: String) -> some View {
        HStack(spacing: 8) {
            if store.isSigning, store.isSigningViaMobile {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
            }
            Text(title).font(.body.weight(.semibold))
        }
        .padding(.horizontal, 6)
    }

    private var help: String {
        if nearbyAvailable, let refusal = store.nearbyRefusal { return refusal }
        if !prefersNearby, store.sourceSignatureKind == .asicContainer { return "Do kontajnera ASiC-E sa podpis mobilom pridať nedá." }
        if !prefersNearby, store.preservesSourceBytes, store.includeVisibleSignature {
            return "Mobilom sa do podpísaného PDF vizuálny podpis vložiť nedá. Odoberte ho alebo podpíšte kartou."
        }
        return prefersNearby
            ? "Podpíšete občianskym preukazom vo svojom iPhone, bez QR kódu. Iné aplikácie nájdete pod šípkou."
            : "Vyberte aplikáciu na podpis občianskym preukazom s NFC."
    }
}

// MARK: - Step 3: Done View
struct SigningDoneView: View {
    let store: SigningSessionStore
    @State private var isInspectorPresented = true

    var body: some View {
        VStack(spacing: 0) {
            previewColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            StickyActionBar {
                Button {
                    store.reset()
                    store.step = .intake
                } label: {
                    Label("Nový podpis", systemImage: "plus")
                }
                .controlSize(.large)

                if let url = store.signedOutputURL {
                    Button {
                        Task { await store.addFurtherSignature(to: url) }
                    } label: {
                        Label("Pridať ďalší podpis", systemImage: "signature")
                    }
                    .controlSize(.large)
                    .disabled(!store.canAddFurtherSignature)
                    .help("Otvorí podpísaný dokument a pridá k nemu ďalší podpis")
                }

                Spacer()

                if let url = store.signedOutputURL {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Label("Ukázať vo Finderi", systemImage: "folder")
                    }
                    .controlSize(.large)

                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Otvoriť", systemImage: "doc.richtext")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        }
        .inspector(isPresented: $isInspectorPresented) {
            ScrollView {
                resultContent
                    .padding(16)
            }
            .safeAreaPadding(.top)
            .chevronWorkspace()
            .inspectorColumnWidth(min: 300, ideal: MacOS27Layout.inspectorIdealWidth, max: 480)
        }
        .toolbar {
            if let url = store.signedOutputURL { SendToolbarItem(files: [url]) }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isInspectorPresented.toggle()
                } label: {
                    Label("Podrobnosti podpisu", systemImage: "sidebar.trailing")
                }
                .help("Zobraziť alebo skryť podrobnosti podpisu")
            }
        }
    }

    private var previewColumn: some View {
        VStack(spacing: 10) {
            if let banner = SignatureBannerModel.make(
                from: store.resultSignatureState,
                // Only a source inspected in this session tells which signature is new.
                newSignatureIDs: SignatureBannerModel.newSignatureIDs(existing: store.existingSignatureState,
                                                                      result: store.resultSignatureState.tree)) {
                SignatureBanner(model: banner,
                                onRevalidate: { Task { await store.revalidateResultSignatures() } },
                                revalidateDisabled: store.isSigning)
            }
            ZStack {
                if let document = store.signedPreviewDocument {
                    PDFKitPreview(document: document)
                } else {
                    ContentUnavailableView(
                        "Náhľad podpísaného súboru",
                        systemImage: "doc.richtext",
                        description: Text("Súbor bol úspešne uložený.")
                    )
                }
            }
            .glassCard(cornerRadius: 12, padding: 6)

            if let url = store.signedOutputURL {
                Label(url.lastPathComponent, systemImage: "doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                    .fileDrag(url)
                    .help("Potiahnite súbor do e-mailu alebo do Findera")
            }
        }
        .padding(14)
    }

    private var resultContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(Color.green.gradient)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Podpis je úspešne uložený")
                        .font(.headline)
                    if let method = store.lastMobileSigningMethod, method.usesChevron7 {
                        Text(method == .chevron7 ? "Podpis z iPhonu s časovou pečiatkou"
                             : "Podpis klienta s časovou pečiatkou").font(.caption)
                        if store.clientMissedReceipt {
                            Text("Spojenie sa skončilo skôr, než klient dostal potvrdenie. Dajte mu vedieť, že podpis máte.")
                                .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                        Text("Kvalifikáciu a zrušenie certifikátu skontrolujete overením podpisu.")
                            .foregroundStyle(.secondary).font(.caption)
                    } else if let result = store.result {
                        Text(result.isLegallyBinding ? "Kvalifikovaný elektronický podpis (KEP)" : "DEMO podpis")
                            .font(.caption)
                            .foregroundStyle(result.isLegallyBinding ? .green : .orange)
                    }
                }
            }

            if let mark = store.lastVisualMark {
                Label(mark.text, systemImage: "signature")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let result = store.result, result.isLegallyBinding, let output = store.signedOutputURL,
               let bytes = result.savedBytes(as: output), (1...DocumentLibrary.maxBytes).contains(bytes.count) {
                DocumentCopyButton(bytes: bytes, output: output)
                    .id(result.signedAt)
            }

            GroupBox("Stav súboru a PDF/A") {
                VStack(alignment: .leading, spacing: 6) {
                    if store.result != nil {
                        Label(store.pdfaPrepared ? "Pred podpisom: PDF/A pripravené" : "Pred podpisom: bez konverzie",
                              systemImage: store.pdfaPrepared ? "checkmark.circle.fill" : "minus.circle")
                            .font(.caption)
                            .foregroundStyle(store.pdfaPrepared ? .green : .secondary)
                    }

                    Label(store.pdfaAfterSign ? "Po podpise: PDF/A zachované"
                          : store.signedOutputURL?.pathExtension.lowercased() == "asice"
                          ? "Po podpise: kontajner ASiC-E (XAdES)" : "Po podpise: PDF s podpisom PAdES",
                          systemImage: store.pdfaAfterSign ? "checkmark.circle.fill" : "info.circle")
                        .font(.caption)
                        .foregroundStyle(store.pdfaAfterSign ? .green : .secondary)
                }
                .padding(4)
            }

            if let identity = store.resultIdentity {
                GroupBox("Použitý certifikát") {
                    VStack(alignment: .leading, spacing: 5) {
                        detailRow("Názov", identity.label)
                        let issuer = store.result?.issuerName(fallback: identity)
                            ?? (identity.describesCertificate ? identity.issuerSummary : "")
                        if !issuer.isEmpty {
                            detailRow("Vydal", issuer)
                        }
                        detailRow("Kvalifikácia", identity.isQualified ? "Kvalifikovaný" : "Nekvalifikovaný")
                        if let validUntil = identity.validUntil {
                            detailRow("Platný do", validUntil.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                    .padding(4)
                }
            }

            if store.lastSignatureTimestamped || store.lastSignatureContentTimestamped {
                GroupBox("Časová pečiatka") {
                    VStack(alignment: .leading, spacing: 5) {
                        let signature = store.resultAddedSignature
                        ForEach(SigningTimestampPresentation.authorityRows(
                            mobileMethod: store.lastMobileSigningMethod,
                            container: store.sourceSignatureKind == .asicContainer,
                            settingsAuthorityName: (store.lastTimestampAuthority ?? store.settings.activeTSA).name,
                            settingsAuthorityURL: (store.lastTimestampAuthority ?? store.settings.activeTSA).url,
                            validatedAuthority: store.resultSignatureState.phase == .validated
                                ? signature?.timestampAuthority : nil), id: \.label) { row in
                            detailRow(row.label, row.value)
                        }
                        if let verdict = store.lastTimestampQualification {
                            Label(verdict.slovakDescription,
                                  systemImage: verdict == .qualified ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(verdict == .qualified ? Color.green : Color.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let signature = store.resultAddedSignature,
                           let signingTime = signature.signingTime {
                            detailRow("Čas podpisu", signingTime.formatted(date: .abbreviated, time: .standard))
                        }
                        if let dataTime = store.resultAddedSignature?.dataTimestamp?.time {
                            detailRow(SignatureTreePresentation.dataTimestampLabel,
                                      dataTime.formatted(date: .abbreviated, time: .standard))
                        }
                        if let timestampTime = store.resultAddedSignature?.timestampTime {
                            detailRow(store.lastSignatureContentTimestamped
                                      ? SignatureTreePresentation.signatureTimestampLabel : "Čas pečiatky",
                                      timestampTime.formatted(date: .abbreviated, time: .standard))
                        }
                        if let detail = store.resultAddedSignature?.detail {
                            detailRow("Validácia", detail)
                        }
                    }
                    .padding(4)
                }
            }
        }
    }
    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

}

// MARK: - Batch Review, Progress & Summary
struct SigningBatchView: View {
    @Bindable var store: SigningSessionStore

    private var selectedIdentity: SigningIdentityInfo? {
        store.identities.first { $0.id == store.selectedIdentityID }
    }

    private var requiresPIN: Bool {
        store.batchNeedsPIN
    }

    private var pinMissing: Bool {
        requiresPIN && store.signingPIN.isEmpty
    }

    private var canStart: Bool {
        store.batchCanStart && !pinMissing
    }

    var body: some View {
        let counts = store.batchCounts
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(detail: headerDetail(counts))
                    batchErrorBanner
                    if store.batchPhase == .signing {
                        progressCard(counts)
                    }
                    if store.batchPhase == .completed || store.batchPhase == .cancelled {
                        summaryCard(counts)
                    }
                    settingsCard(outputCount: store.batchItems.count - counts.failed)
                    itemsCard
                }
                .padding(20)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }

            StickyActionBar {
                actionBar(counts)
            }
        }
        .toolbar {
            if store.batchPhase == .completed || store.batchPhase == .cancelled, !store.batchOutputs.isEmpty {
                SendToolbarItem(files: store.batchOutputs)
            }
        }
        .alert(item: $store.batchErrorDecisionRequest) { request in
            Alert(
                title: Text(request.title),
                message: Text("\(request.displayName)\n\(request.errorMessage)"),
                primaryButton: .default(Text("Pokračovať na ďalšie")) {
                    store.decideBatchFailure(.continueBatch)
                },
                secondaryButton: .destructive(Text("Zastaviť dávku")) {
                    store.decideBatchFailure(.stopBatch)
                }
            )
        }
    }

    private func header(detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: headerIcon)
                .font(.title2)
                .foregroundStyle(headerTint)
                .frame(width: 38, height: 38)
                .background(headerTint.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle)
                    .font(.title2.weight(.bold))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Dávka podpisov")
        .accessibilityValue("\(headerTitle). \(detail)")
    }

    @ViewBuilder
    private var batchErrorBanner: some View {
        if let error = store.lastError, !error.isEmpty {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.red.opacity(0.18), lineWidth: 1)
                )
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Chyba dávky")
                .accessibilityValue(error)
        }
    }

    /// Options can change until the batch starts; afterwards they show what was used.
    private var settingsEditable: Bool {
        store.batchPhase == .ready || store.batchPhase == .idle
    }

    private var settingsBusy: Bool {
        store.batchPhase == .preflighting || store.batchPhase == .signing
    }

    /// A binding that takes the change into a ready batch at once.
    private func batchOption<Value>(
        _ keyPath: ReferenceWritableKeyPath<SigningSessionStore, Value>
    ) -> Binding<Value> {
        Binding(
            get: { store[keyPath: keyPath] },
            set: { newValue in
                store[keyPath: keyPath] = newValue
                store.refreshReadyBatchOptions()
            })
    }

    private func settingsCard(outputCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Nastavenie dávky", systemImage: "slider.horizontal.3")
                .labelStyle(ChevronSectionLabelStyle())

            Form {
                certificateRow
                if requiresPIN {
                    pinRow
                }

                Picker("Formát podpisu", selection: batchOption(\.outputFormat)) {
                    Text("PAdES").tag(SigningOutputFormat.embeddedPAdES)
                    Text("ASiC-E (XAdES)").tag(SigningOutputFormat.attachedASIC)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .disabled(!settingsEditable)

                if store.outputFormat == .attachedASIC {
                    Picker("Balenie", selection: batchOption(\.batchASiCPackaging)) {
                        Text("Samostatný kontajner pre každý dokument")
                            .tag(AppSettings.BatchASiCPackaging.perDocument)
                        Text("Jeden spoločný kontajner")
                            .tag(AppSettings.BatchASiCPackaging.combined)
                    }
                    .pickerStyle(.radioGroup)
                    .disabled(!settingsEditable)

                    if store.batchASiCPackaging == .combined {
                        LabeledContent("Názov kontajnera") {
                            HStack(spacing: 4) {
                                TextField(
                                    "Názov kontajnera",
                                    text: batchOption(\.batchContainerName),
                                    prompt: Text(store.batchContainerDefaultName))
                                    .labelsHidden()
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: 280)
                                Text(".asice")
                                    .foregroundStyle(.secondary)
                            }
                            .disabled(!settingsEditable)
                        }
                    }
                }

                LabeledContent("Výstup") {
                    Text(outputSummary(count: outputCount))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LabeledContent("Časová pečiatka") {
                    VStack(alignment: .leading, spacing: 6) {
                        // A batch signs with the card only, which with the engine always timestamps.
                        let timestampLocked = store.signingProvider.alwaysAddsQualifiedTimestamp
                        Toggle(
                            "Pridať kvalifikovanú časovú pečiatku (QTS)",
                            isOn: timestampLocked ? .constant(true) : batchOption(\.includeQualifiedTimestamp))
                            .toggleStyle(.checkbox)
                            .disabled(timestampLocked)
                        if timestampLocked {
                            Text(SigningSessionStore.cardAlwaysTimestampsNote)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let note = store.qualifiedTimestampContentNote {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if store.includeQualifiedTimestamp || timestampLocked {
                            Picker("Služba TSA", selection: batchOption(\.selectedTSAURL)) {
                                ForEach(store.settings.availableTSAServers) { server in
                                    Text(server.name).tag(server.url)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                            .accessibilityLabel("Služba časovej pečiatky")
                            if let warning = store.timestampAuthorityWarning {
                                Label(warning, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let note = store.batchTimestampAuthorityNote {
                                Label(note, systemImage: "info.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .disabled(!settingsEditable)
                }

                LabeledContent("PDF/A") {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(
                            "Konvertovať do PDF/A pred podpisom",
                            isOn: batchOption(\.convertToPDFA))
                            .toggleStyle(.checkbox)
                        if store.convertToPDFA {
                            Text("Už podpísané PDF sa nekonvertujú, aby ostali ich podpisy platné.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .disabled(!settingsEditable)
                }

                LabeledContent("Vizuálny podpis") {
                    Text(visualStampSummary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.columns)

            if let optionsError = store.batchOptionsError {
                Label(optionsError, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if store.batchSettingsSnapshot == nil, store.batchPhase == .preflighting {
                Text("Kontrolujem certifikát a dokumenty…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(padding: 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spoločné nastavenia dávky")
    }

    private var certificateRow: some View {
        LabeledContent("Podpisový certifikát") {
            HStack(spacing: 6) {
                Text(certificateSummary)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button {
                    Task { await refreshCertificate() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Znova načítať certifikát z karty")
                .disabled(settingsBusy)
                .accessibilityLabel("Obnoviť podpisový certifikát")
            }
        }
    }

    private var pinRow: some View {
        LabeledContent("PIN") {
            VStack(alignment: .leading, spacing: 4) {
                SecureField("PIN karty", text: $store.signingPIN, prompt: Text("Zadajte PIN karty"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .disabled(settingsBusy)
                    .accessibilityLabel("PIN podpisovej karty")
                    .accessibilityValue(
                        store.signingPIN.isEmpty ? "PIN nie je zadaný" : "PIN je zadaný")
                Text("PIN sa používa iba počas tejto dávky a neukladá sa.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var certificateSummary: String {
        store.batchSettingsSnapshot?.identityLabel
            ?? selectedIdentity?.label
            ?? "Overí sa pri kontrole dávky"
    }

    private var visualStampSummary: String {
        let enabled = store.batchSettingsSnapshot?.includeVisibleSignature ?? store.takesVisualMark
        return enabled
            ? "Vloží sa na miesto zvolené v náhľade dokumentu"
            : "Nevloží sa (vkladá sa v náhľade dokumentu)"
    }

    /// What the batch writes with the options as they are now.
    private func outputSummary(count: Int) -> String {
        switch store.outputFormat {
        case .embeddedPAdES:
            return "Podpis priamo v PDF: \(Self.documentCount(count)), každý ako …_podpisane.pdf."
        case .attachedASIC:
            if store.batchASiCPackaging == .combined {
                let name = store.batchItems.first { $0.state != .failed }?.plannedOutputURL?.lastPathComponent
                    ?? "\(store.batchSettingsSnapshot?.containerStem ?? store.batchContainerDefaultName).asice"
                return "Jeden kontajner \(name) so všetkými dokumentmi (\(count))."
            }
            return "\(Self.containerCount(count)), každý dokument vo vlastnom …_podpisane.asice."
        }
    }

    private static func documentCount(_ count: Int) -> String {
        switch count {
        case 1: "1 dokument"
        case 2...4: "\(count) dokumenty"
        default: "\(count) dokumentov"
        }
    }

    private static func containerCount(_ count: Int) -> String {
        switch count {
        case 1: "1 kontajner"
        case 2...4: "\(count) kontajnery"
        default: "\(count) kontajnerov"
        }
    }

    private var itemsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Dokumenty v dávke", systemImage: "doc.on.doc")
                    .labelStyle(ChevronSectionLabelStyle())
                Spacer()
                Text("\(store.batchItems.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            let rows = ForEach(store.batchItems) { item in
                batchItemRow(item)
            }
            // Keep short batches eager. Preflight still checks every document independently of the visible rows.
            if store.batchItems.count > 20 {
                LazyVStack(alignment: .leading, spacing: 10) { rows }
            } else {
                rows
            }
        }
        .glassCard(padding: 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Dokumenty v dávke, \(store.batchItems.count) položiek")
    }

    private func batchItemRow(_ item: SigningSessionStore.BatchItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: itemIcon(item.state))
                    .foregroundStyle(itemTint(item.state))
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(itemStateLabel(item))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(itemTint(item.state))
                        Text(inputAvailability(item.url))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let inspectionState = item.inputSignatureState {
                        Text("Podpisy vstupu: \(inputSignatureStateLabel(inspectionState))")
                            .font(.caption2)
                        .foregroundStyle(inspectionState == .valid ? Color.secondary : Color.red)
                    }
                    if let plannedOutputURL = item.plannedOutputURL {
                        Text(
                            item.outputURL == nil
                                ? "Plánovaný výstup: \(plannedOutputURL.lastPathComponent)"
                                : "Výstup: \(plannedOutputURL.lastPathComponent)"
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    }
                }
                .contentShape(Rectangle())
                .fileDrag(item.state == .signed ? item.outputURL : nil)

                Spacer(minLength: 0)

                if let outputURL = item.outputURL, item.state == .signed {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help("Ukázať výstup vo Finderi")
                    .accessibilityLabel("Ukázať výstup dokumentu \(item.displayName) vo Finderi")
                    .accessibilityValue(outputURL.lastPathComponent)
                }
            }

            if let note = item.stampNote, item.state != .failed {
                Label(note, systemImage: "signature")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 27)
            }

            if let error = item.errorMessage, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .padding(.leading, 27)
            }

            if item.stampUnavailable, item.state == .failed, store.batchPhase == .ready {
                Button("Podpísať bez vizuálneho podpisu") {
                    store.signBatchItemWithoutVisualStamp(item.id)
                }
                .controlSize(.small)
                .padding(.leading, 27)
                .accessibilityLabel("Podpísať dokument \(item.displayName) bez vizuálneho podpisu")
                .help("Ostatné dokumenty v dávke dostanú vizuálny podpis na zvolenom mieste.")
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Dokument \(item.displayName)")
        .accessibilityValue(itemAccessibilityValue(item))
    }

    private func progressCard(_ counts: SigningSessionStore.BatchCounts) -> some View {
        let total = max(store.batchItems.count, 1)
        let currentName = store.batchCurrentIndex.flatMap { index in
            store.batchItems.indices.contains(index) ? store.batchItems[index].displayName : nil
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Priebeh podpisovania", systemImage: "arrow.triangle.2.circlepath")
                    .labelStyle(ChevronSectionLabelStyle())
                Spacer()
                Text("\(counts.signed) z \(store.batchItems.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: Double(counts.signed), total: Double(total))
                .progressViewStyle(.linear)
                .tint(.accentColor)

            if let currentName {
                Label("Aktuálny dokument: \(currentName)", systemImage: "signature")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                progressMetric("Hotové", count: counts.signed, tint: .green, symbol: "checkmark.circle.fill")
                progressMetric("Bez výstupu", count: counts.failed, tint: .red, symbol: "xmark.circle.fill")
            }
        }
        .glassCard(padding: 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Priebeh podpisovania")
        .accessibilityValue(
            "\(counts.signed) z \(store.batchItems.count) hotových, \(counts.failed) bez výstupu"
            + (currentName.map { ", podpisuje sa \($0)" } ?? "")
        )
    }

    private func progressMetric(_ title: String, count: Int, tint: Color, symbol: String) -> some View {
        Label("\(title): \(count)", systemImage: symbol)
            .font(.caption)
            .foregroundStyle(tint)
    }

    private func summaryCard(_ counts: SigningSessionStore.BatchCounts) -> some View {
        let warning = "Pred novým podpisom overte nepotvrdené výsledky. Opakovanie dávky tieto dokumenty vynechá."
        return VStack(alignment: .leading, spacing: 12) {
            Label(
                store.batchPhase == .completed ? "Dávka dokončená" : "Dávka zrušená",
                systemImage: store.batchPhase == .completed
                    ? "checkmark.seal.fill"
                    : "pause.circle.fill"
            )
            .font(.headline)
            .foregroundStyle(store.batchPhase == .completed ? .green : .orange)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), alignment: .leading),
                    GridItem(.flexible(), alignment: .leading)
                ],
                spacing: 8
            ) {
                summaryMetric("Úspešné", count: counts.signed, tint: .green)
                summaryMetric("Neúspešné", count: counts.retryable, tint: .red)
                if counts.unconfirmed > 0 {
                    summaryMetric("Nepotvrdené", count: counts.unconfirmed, tint: .orange)
                }
                summaryMetric("Preskočené", count: counts.skipped, tint: .orange)
                summaryMetric("Zrušené", count: counts.cancelled, tint: .secondary)
            }
            if counts.unconfirmed > 0 {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
        .glassCard(padding: 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Záverečné zhrnutie dávky")
        .accessibilityValue(
            "\(counts.signed) úspešných, \(counts.retryable) neúspešných, "
            + "\(counts.skipped) preskočených, \(counts.cancelled) zrušených"
            + (counts.unconfirmed > 0 ? ", \(counts.unconfirmed) nepotvrdených. \(warning)" : "")
        )
    }

    private func summaryMetric(_ title: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(tint)
                .frame(width: 8, height: 8)
            Text("\(title): \(count)")
                .font(.caption)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue("\(count)")
    }

    @ViewBuilder
    private func actionBar(_ counts: SigningSessionStore.BatchCounts) -> some View {
        switch store.batchPhase {
        case .preflighting:
            ProgressView("Kontrolujem dokumenty a vstupné podpisy…")
                .font(.callout)
            Spacer()
            Button("Zrušiť kontrolu") {
                store.cancelBatch()
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Zrušiť kontrolu dávky")
            .accessibilityValue("Kontrola preflightu prebieha")
        case .ready, .idle:
            Button {
                beginNewBatch()
            } label: {
                Label("Iná dávka", systemImage: "chevron.left")
            }
            .controlSize(.large)
            .accessibilityLabel("Vybrať inú dávku")

            if !store.batchItems.isEmpty {
                Button {
                    let ids = store.batchItems.map(\.id)
                    Task { await store.prepareBatch(ids: ids) }
                } label: {
                    Label("Znova skontrolovať", systemImage: "arrow.clockwise")
                }
                .controlSize(.large)
                .disabled(store.batchPhase == .preflighting || store.batchPhase == .signing)
                .accessibilityLabel("Znova skontrolovať dávku")
                .accessibilityValue("Spustiť preflight dokumentov a nastavení")
            }

            Spacer()

            if canStart {
                Button {
                    Task { await store.startBatch() }
                } label: {
                    Label("Spustiť dávku", systemImage: "signature")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel("Spustiť dávku podpisov")
                .accessibilityValue("\(counts.pending) dokumentov čaká na podpis")
            } else if store.batchPhase == .ready {
                Text(
                    pinMissing
                        ? "Zadajte PIN a znova skontrolujte dávku."
                        : store.batchOptionsError
                            ?? "Odstráňte blokujúce problémy pred spustením."
                )
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityLabel("Dávku nie je možné spustiť")
                    .accessibilityValue(
                        pinMissing
                            ? "Zadajte PIN a znova skontrolujte dávku"
                            : "Odstráňte blokujúce problémy"
                    )
            }
        case .signing:
            Text(store.batchStopsAfterCurrent ? "Čakám na výsledok podpisu…" : "Podpisujem dokumenty…")
                .font(.callout)
            Spacer()
            Button(store.batchStopsAfterCurrent ? "Zastavujem…" : "Zastaviť dávku") {
                store.stopBatchAfterCurrent()
            }
            .buttonStyle(.bordered)
            .disabled(store.batchStopsAfterCurrent)
            .help("Chevron7 počká na výsledok už odoslaného podpisu. Ďalší sa nespustí.")
        case .completed, .cancelled:
            Button {
                beginNewBatch()
            } label: {
                Label("Nová dávka", systemImage: "plus")
            }
            .controlSize(.large)
            .accessibilityLabel("Začať novú dávku")

            Spacer()

            if counts.retryable > 0 {
                Button {
                    Task { await store.retryFailedBatchItems() }
                } label: {
                    Label("Opakovať neúspešné", systemImage: "arrow.clockwise")
                }
                .accessibilityHint("Nepotvrdené podpisy sa neopakujú.")
                .controlSize(.large)
                .accessibilityLabel("Opakovať neúspešné dokumenty")
                .accessibilityValue("\(counts.retryable) dokumentov")
            }

            if store.batchItems.contains(where: { $0.outputURL != nil }) {
                Button {
                    revealOutputs()
                } label: {
                    Label("Ukázať výstupy", systemImage: "folder")
                }
                .controlSize(.large)
                .accessibilityLabel("Ukázať podpísané výstupy vo Finderi")
                .accessibilityValue("\(counts.signed) súborov")
            }

            Button {
                exportLog()
            } label: {
                Label("Exportovať protokol…", systemImage: "square.and.arrow.down")
            }
            .controlSize(.large)
            .accessibilityLabel("Exportovať protokol dávky")
            .accessibilityValue("Uložiť textový protokol do vybraného súboru")
        }
    }

    private var headerTitle: String {
        switch store.batchPhase {
        case .preflighting: "Kontrola dávky"
        case .ready: "Dávka pripravená na podpis"
        case .signing: "Podpisovanie dávky"
        case .completed: "Dávka dokončená"
        case .cancelled: "Dávka zrušená"
        case .idle: "Kontrola dávky"
        }
    }

    private func headerDetail(_ counts: SigningSessionStore.BatchCounts) -> String {
        switch store.batchPhase {
        case .preflighting:
            "Overujem súbory, nastavenia a vstupné elektronické podpisy."
        case .ready:
            counts.failed > 0
                ? "Niektoré dokumenty obsahujú blokujúce problémy."
                : "Počet dokumentov pripravených na podpis: \(counts.pending)"
        case .signing:
            "Dokumenty sa podpisujú postupne. Výstupy sa ukladajú bezpečne."
        case .completed:
            "Skontrolujte výsledok pri každom dokumente."
        case .cancelled:
            "Podpisovanie sa zastavilo. Hotové výstupy zostali zachované."
        case .idle:
            "Kontrola dávky sa nedokončila."
        }
    }

    private var headerIcon: String {
        switch store.batchPhase {
        case .preflighting: "checklist"
        case .ready: "signature"
        case .signing: "arrow.triangle.2.circlepath"
        case .completed: "checkmark.seal.fill"
        case .cancelled: "pause.circle.fill"
        case .idle: "exclamationmark.triangle.fill"
        }
    }

    private var headerTint: Color {
        switch store.batchPhase {
        case .preflighting, .signing: .accentColor
        case .ready: .blue
        case .completed: .green
        case .cancelled: .orange
        case .idle: .red
        }
    }

    private func itemAccessibilityValue(_ item: SigningSessionStore.BatchItem) -> String {
        var value = "\(itemStateLabel(item)); \(inputAvailability(item.url))"
        if let inspectionState = item.inputSignatureState {
            value += "; vstupné podpisy \(inputSignatureStateLabel(inspectionState))"
        }
        if let detail = item.inputSignatureDetail, !detail.isEmpty {
            value += "; detail \(detail)"
        }
        if let error = item.errorMessage, !error.isEmpty {
            value += "; blokovanie: \(error)"
        }
        if let planned = item.plannedOutputURL, item.outputURL == nil {
            value += "; plánovaný výstup \(planned.lastPathComponent)"
        }
        if let output = item.outputURL {
            value += "; výstup \(output.lastPathComponent)"
        }
        return value
    }

    private func inputAvailability(_ url: URL) -> String {
        FileManager.default.isReadableFile(atPath: url.path) ? "Vstup dostupný" : "Vstup nedostupný"
    }

    private func inputSignatureStateLabel(
        _ state: InputSignatureInspectionResult.State
    ) -> String {
        switch state {
        case .valid: "Overené"
        case .invalid: "Neplatné alebo konfliktné"
        case .unknown: "Neznáme"
        case .unavailable: "Nedostupné"
        }
    }

    private func itemIcon(_ state: SigningSessionStore.BatchItemState) -> String {
        switch state {
        case .pending: "circle"
        case .signing: "arrow.triangle.2.circlepath"
        case .signed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .skipped: "forward.end"
        case .cancelled: "xmark.circle"
        }
    }

    private func itemTint(_ state: SigningSessionStore.BatchItemState) -> Color {
        switch state {
        case .pending: .secondary
        case .signing: .accentColor
        case .signed: .green
        case .failed: .red
        case .skipped: .orange
        case .cancelled: .secondary
        }
    }

    private func itemStateLabel(_ item: SigningSessionStore.BatchItem) -> String {
        if item.signatureUnconfirmed { return "Nepotvrdené" }
        return switch item.state {
        case .pending: "Čaká"
        case .signing: "Podpisuje sa"
        case .signed: "Podpísané"
        case .failed: "Zlyhalo"
        case .skipped: "Preskočené"
        case .cancelled: "Zrušené"
        }
    }

    private func outputFormatLabel(_ format: SigningOutputFormat) -> String {
        switch format {
        case .embeddedPAdES: "PAdES"
        case .attachedASIC: "ASiC-E / XAdES"
        }
    }

    private func beginNewBatch() {
        store.batchItems = []
        store.batchPhase = .idle
        store.batchErrorDecisionRequest = nil
        store.reset()
        store.step = .intake
    }

    private func refreshCertificate() async {
        await store.refreshIdentities()
        if !store.signingProviderIsDemo, !store.signingPIN.isEmpty || store.selectedCardAsksForBOK {
            await store.resolveCertificateForPreview(force: true)
        }
    }

    private func revealOutputs() {
        let outputs = store.batchOutputs
        guard !outputs.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(outputs)
    }

    private func exportLog() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "chevron7-davka.txt"
        panel.message = "Vyberte miesto na uloženie protokolu dávky."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try batchLog().write(to: url, atomically: true, encoding: .utf8)
            } catch {
                store.lastError = "Protokol sa nepodarilo uložiť: \(error.localizedDescription)"
            }
        }
    }

    private func batchLog() -> String {
        let counts = store.batchCounts
        var lines = [
            "Chevron7: protokol podpisovania dávky",
            "Stav: \(headerTitle)",
            "Úspešné: \(counts.signed)",
            "Neúspešné: \(counts.retryable)",
            "Nepotvrdené: \(counts.unconfirmed)",
            "Preskočené: \(counts.skipped)",
            "Zrušené: \(counts.cancelled)",
        ]
        if let snapshot = store.batchSettingsSnapshot {
            lines.append("Formát: \(outputFormatLabel(snapshot.outputFormat))")
            if snapshot.outputFormat == .attachedASIC {
                lines.append(snapshot.containerStem.map { "Balenie: jeden kontajner \($0).asice" }
                    ?? "Balenie: samostatný kontajner pre každý dokument")
            }
            lines.append("Časová pečiatka: \(snapshot.includeQualifiedTimestamp ? (snapshot.tsaURL ?? "zapnutá") : "vypnutá")")
            if snapshot.includeContentTimestamp {
                lines.append("\(SignatureTreePresentation.dataTimestampLabel): zapnutá")
            }
            lines.append("PDF/A: \(snapshot.convertToPDFA ? "zapnuté" : "vypnuté")")
        }
        lines += ["", "Dokumenty:"]

        for item in store.batchItems {
            lines.append("- \(item.displayName): \(itemStateLabel(item))")
            lines.append("  Vstup: \(item.url.path)")
            if let outputURL = item.outputURL {
                lines.append("  Výstup: \(outputURL.path)")
            }
            if let error = item.errorMessage, !error.isEmpty {
                lines.append("  Chyba: \(error)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
