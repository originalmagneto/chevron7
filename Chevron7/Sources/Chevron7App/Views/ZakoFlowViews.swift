// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI
import Chevron7Kit
import PDFKit
import UniformTypeIdentifiers
import AppKit

struct ZakoFlowView: View {
    @Bindable var store: ZakoSessionStore
    @State private var showOpenPanel = false
    @State private var isTargeted = false

    var body: some View {
        headedStepContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaPadding(.top)
            .chevronWorkspace()
            .contentShape(Rectangle())
            .overlay {
                if isTargeted { targetedOverlay }
            }
            .onDrop(of: [UTType.pdf, .jpeg, .png, .tiff] + ContainerFileTypes.asice, isTargeted: $isTargeted) { providers in
                store.direction == .electronicToElectronic ? handleElectronicDrop(providers) : handleDrop(providers)
            }
            // The opened stored conversion was deleted in the Register or ended elsewhere:
            // nothing is left to sign, so ZaKo starts afresh.
            .onChange(of: store.recordFirstPending == nil) { _, isGone in
                guard isGone, store.isLoadedPendingConversion, !store.isAuthorizing else { return }
                store.resetSession(keepingProfile: true)
            }
            .sheet(item: cardPromptSheet) { prompt in
                ZakoCardPromptSheet(store: store, prompt: prompt)
                    .interactiveDismissDisabled()
            }
            .alert(cloudConsentTitle, isPresented: cloudConsentShown, presenting: store.cloudConsentRequest) { request in
                Button("Odoslať na \(request.host)") { store.answerCloudConsent(allow: true) }
                Button("Len v tomto Macu", role: .cancel) { store.answerCloudConsent(allow: false) }
            } message: { request in
                Text("Režim AI v Nastaveniach posiela obrázky strán na server \(request.host). Ide o dokument klienta. Bez súhlasu prebehne detekcia len v tomto Macu. Bezpečnostné prvky vždy kontrolujete vy.")
            }
            .toolbar {
                if store.step != .intake {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            store.resetSession(keepingProfile: true)
                            store.step = .intake
                        } label: {
                            Label("Iný dokument", systemImage: "chevron.left")
                        }
                        .help("Vybrať iný dokument na konverziu")
                        .disabled(store.isAuthorizing || store.isCardFlowActive)
                    }
            }
        }
    }

    private var cloudConsentTitle: String {
        "Odoslať strany dokumentu na \(store.cloudConsentRequest?.host ?? "server")?"
    }

    /// Closing the alert any other way is a refusal: nothing leaves the Mac.
    private var cloudConsentShown: Binding<Bool> {
        Binding(
            get: { store.cloudConsentRequest != nil },
            set: { shown in
                guard !shown, store.cloudConsentRequest != nil else { return }
                store.answerCloudConsent(allow: false)
            })
    }

    /// The card prompts that need a sheet: the PIN and "Vložte kartu". "Kontrolujem kartu…"
    /// shows inline in the authorize step's action bar.
    private var cardPromptSheet: Binding<ZakoCardPrompt?> {
        Binding(
            get: { store.cardPrompt == .checkingCard ? nil : store.cardPrompt },
            set: { prompt in
                // The sheet closing because the flow moved on to the inline check changes nothing.
                if prompt == nil, store.cardPrompt == .checkingCard { return }
                store.cardPrompt = prompt
            })
    }

    /// Every step after intake sits under the conversion header (document, steps, order,
    /// output, EZZK environment); the window subtitle still names the step.
    private var headedStepContent: some View {
        VStack(spacing: 0) {
            if store.step != .intake {
                ZakoConversionHeader(model: store.conversionHeaderModel)
                Divider()
            }
            stepContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
        switch store.step {
        case .intake:
            IntakeView(store: store, showOpenPanel: $showOpenPanel)
        case .analysis:
            AnalysisCanvasView(store: store)
        case .verification:
            ZakoVerificationView(store: store)
        case .attestation:
            if store.direction == .electronicToElectronic {
                E2EAttestationFormView(store: store)
            } else {
                AttestationFormView(store: store)
                    .task(id: store.currentRecordID) {
                        store.preparePreflight()
                    }
            }
        case .authorize:
            AuthorizeView(store: store)
        case .done:
            DoneView(store: store)
        }
    }

    /// E→E: a signed PDF or an ASiC-E, always the original file itself (its bytes are the
    /// original's fingerprint), never a converted image.
    private func handleElectronicDrop(_ providers: [NSItemProvider]) -> Bool {
        let types = ContainerFileTypes.documents
        guard let (provider, type) = providers.lazy.compactMap({ provider in
            types.first { provider.hasItemConformingToTypeIdentifier($0.identifier) }.map { (provider, $0) }
        }).first else {
            store.lastError = "Zaručená konverzia elektronického dokumentu prijíma PDF alebo kontajner ASiC-E."
            return false
        }
        DroppedFileURL.load(from: provider, typeIdentifier: type.identifier) { sourceURL in
            guard let sourceURL else {
                Task { @MainActor in store.lastError = "Súbor sa nepodarilo otvoriť." }
                return
            }
            Task { @MainActor in
                await store.loadElectronicOriginal(at: sourceURL,
                                                   outputDirectory: sourceURL.deletingLastPathComponent(),
                                                   sourceName: sourceURL.deletingPathExtension().lastPathComponent)
            }
        }
        return true
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let pdfProvider = providers.first { $0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }
        let imageTypes = [UTType.jpeg, .png, .tiff, .heic]
        let imageProvider = imageTypes.first { type in
            providers.contains { $0.hasItemConformingToTypeIdentifier(type.identifier) }
        }

        let isPDF = pdfProvider != nil
        let typeIdentifier = isPDF ? UTType.pdf.identifier : (imageProvider?.identifier ?? UTType.png.identifier)
        guard let provider = pdfProvider ?? providers.first else {
            return false
        }

        // A dropped PDF keeps its folder and name (`DroppedFileURL`); only a drop
        // that carries no file falls back to bytes.
        let bytesFileName = DroppedFileURL.pdfName(suggested: provider.suggestedName)
        let loadBytes: @Sendable () -> Void = {
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                guard let data else { return }
                Task { @MainActor in
                    guard let tempURL = DroppedFileURL.temporaryFile(named: bytesFileName) else {
                        store.lastError = "Import dokumentu sa nepodaril."
                        return
                    }

                    if isPDF || data.starts(with: Data("%PDF".utf8)) {
                        do {
                            try data.write(to: tempURL)
                        } catch {
                            store.lastError = "Import dokumentu sa nepodaril: \(error.localizedDescription)"
                            return
                        }
                    } else if let converted = ImageToPDFConverter.pdf(fromImageData: data) {
                        do {
                            try converted.write(to: tempURL)
                        } catch {
                            store.lastError = "Prevod obrázka sa nepodaril: \(error.localizedDescription)"
                            return
                        }
                    } else {
                        store.lastError = "Vstupný súbor sa nepodarilo previesť do PDF."
                        return
                    }
                    await store.loadDocument(at: tempURL)
                }
            }
        }

        guard isPDF else {
            loadBytes()
            return true
        }
        DroppedFileURL.load(from: provider, typeIdentifier: typeIdentifier) { sourceURL in
            guard let sourceURL else {
                loadBytes()
                return
            }
            Task { @MainActor in
                await store.loadDocument(at: sourceURL,
                                         outputDirectory: sourceURL.deletingLastPathComponent(),
                                         sourceName: sourceURL.deletingPathExtension().lastPathComponent)
            }
        }
        return true
    }
}

// MARK: - Intake View for ZaKo
struct IntakeView: View {
    @Bindable var store: ZakoSessionStore
    @Binding var showOpenPanel: Bool

    var body: some View {
        ScrollView {
            intakeContent
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var intakeContent: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text("Pôvodný dokument je")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Picker("Pôvodný dokument", selection: $store.direction) {
                    Label("Listinný", systemImage: "doc.text").tag(ConversionDirection.paperToElectronic)
                    Label("Elektronický", systemImage: "signature").tag(ConversionDirection.electronicToElectronic)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.large)
                .fixedSize()
                .help("Listinný originál sa naskenuje a analyzuje; elektronický, ktorý klient podpísal, sa overí.")
            }

            DropzoneArtwork(icon: isElectronic ? "signature" : "arrow.down.doc.fill")
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(isElectronic ? "Potiahnite dokument podpísaný klientom sem" : "Potiahnite naskenovaný dokument sem")
                    .font(.title.weight(.bold))
                    .accessibilityAddTraits(.isHeader)

                Text(isElectronic
                     ? "PDF alebo kontajner .asice, ktorý klient podpísal. Chevron7 overí jeho podpisy a časové pečiatky (§ 36 ods. 4 zákona č. 305/2013 Z. z.) a pripojí osvedčovaciu doložku."
                     : "Originál alebo úradne osvedčená kópia vo formáte PDF. Chevron7 automaticky analyzuje strany, listy a bezpečnostné prvky podľa § 35-39 zákona č. 305/2013 Z. z.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 500)

                if isElectronic {
                    Text("V ostrej evidencii treba podpisy klienta overiť aj kvalifikovanou službou validácie (§ 3 ods. 4 vyhlášky č. 70/2021 Z. z.).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 500)
                }
            }

            HStack(spacing: 12) {
                Button {
                    openPanel()
                } label: {
                    Label("Vybrať súbor…", systemImage: "folder")
                        .font(.body.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                }
                .keyboardShortcut("o", modifiers: [.command, .option])
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                if !isElectronic {
                    ContinuityCameraButton(title: "Z iPhonu…") { pdf in
                        Task { await store.importScan(pdfData: pdf) }
                    }
                    .fixedSize()
                    .accessibilityLabel("Naskenovať listinu iPhonom alebo iPadom")
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { conversionFeatures }
                VStack(alignment: .leading, spacing: 6) { conversionFeatures }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, 4)

            if let error = store.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(8)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    @ViewBuilder
    private var conversionFeatures: some View {
        if isElectronic {
            Label("Overenie podpisov", systemImage: "checkmark.seal")
        } else {
            Label("Automatická AI detekcia", systemImage: "brain.head.profile")
        }
        Label("Výpočet SHA-256 odtlačku", systemImage: "number.square")
        Label("Osvedčovacia doložka", systemImage: "building.columns")
    }

    private var isElectronic: Bool { store.direction == .electronicToElectronic }

    private func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = isElectronic ? ContainerFileTypes.documents : [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = isElectronic
            ? "Vyberte dokument podpísaný klientom (PDF alebo ASiC-E)."
            : "Vyberte naskenovaný dokument na zaručenú konverziu."
        let electronic = isElectronic
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                if electronic {
                    await store.loadElectronicOriginal(at: url)
                } else {
                    await store.loadDocument(at: url)
                }
            }
        }
    }
}

// MARK: - PDFKit Preview Wrapper
struct PDFKitPreview: NSViewRepresentable {
    let document: PDFDocument
    var stampState: StampOverlayState? = nil

    struct StampOverlayState {
        var rect: NormalizedRect
        var pageIndex: Int
        var image: NSImage?
        var title: String
        var onChange: (NormalizedRect) -> Void
    }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document {
            view.document = document
        }
    }
}
