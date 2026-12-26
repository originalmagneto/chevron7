// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Chevron7Kit

/// Dates in the E→E screens as an advocate reads them (Slovak, to the second).
enum E2EDateText {
    static func string(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: .standard)
            .locale(Locale(identifier: "sk_SK")))
    }
}

/// Shared by the verification inspector and both conversion clause forms.
struct ZakoSection<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .labelStyle(ChevronSectionLabelStyle())
            VStack(alignment: .leading, spacing: 10) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(padding: 14)
        }
    }
}

/// E→E step 2: the client's signatures verified against the trusted lists (§ 36 ods. 4
/// písm. a) a b) zákona č. 305/2013 Z. z.), what the new document will be, and in Ostrá
/// evidencia the qualified validation service's sealed report. Laid out like the P→E
/// analysis step: the document on the left, an inspector of cards on the right.
struct ZakoVerificationView: View {
    @Bindable var store: ZakoSessionStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Group {
                    if let document = store.document {
                        PDFKitPreview(document: document)
                    } else {
                        Color(nsColor: .underPageBackgroundColor)
                    }
                }
                .frame(minWidth: 300, maxWidth: .infinity)

                ZakoVerificationInspector(store: store)
            }

            StickyActionBar {
                Button {
                    Task { await store.verifyElectronicOriginal() }
                } label: {
                    Label("Overiť znova", systemImage: "arrow.clockwise")
                }
                .controlSize(.large)
                .disabled(store.isVerifying)

                Button {
                    saveReport()
                } label: {
                    Label("Uložiť správu o overení…", systemImage: "square.and.arrow.down")
                }
                .controlSize(.large)
                .disabled(store.validationReportForSaving == nil || store.isVerifying)

                Spacer()

                Button {
                    store.step = .attestation
                } label: {
                    HStack(spacing: 6) {
                        Text("Pokračovať na doložku")
                        Image(systemName: "chevron.right")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!store.canLeaveVerification)
            }
        }
    }

    nonisolated static func detailKey(_ authorization: ElectronicOriginal.Authorization) -> String {
        SignatureRowModel.detailKey(authorization)
    }

    private func saveReport() {
        guard let report = store.validationReportForSaving else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = report.fileName
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try report.data.write(to: url, options: [.atomic])
                DocumentLibrary.noteOwn(url)
            } catch {
                store.verificationError = "Správu o overení sa nepodarilo uložiť: \(error.localizedDescription)"
            }
        }
    }
}

/// The independent inspector owns expansion and measurement state for its rows.
struct ZakoVerificationInspector: View {
    @Bindable var store: ZakoSessionStore
    @State private var confirmingUndetermined = false
    /// Signatures whose "Technický detail" is open.
    @State private var expandedDetails: Set<String> = []
    /// Measured heights of the file rows, so the reorderable list shows every row in the inspector.
    @State private var fileRowHeights: [String: CGFloat] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if store.isVerifying {
                    verifyingCard
                } else if let error = store.verificationError {
                    ZakoNotice(title: "Podpisy sa nepodarilo overiť", message: error, tone: .failure)
                } else if let original = store.electronicOriginal {
                    verdictLine(original)
                    verdictCard(original)
                    if original.kind == .asicEMultiple {
                        filesSection(original)
                    }
                    authorizationsSection(original)
                    documentSection(original)
                    newDocumentSection(original)
                    qualifiedSection
                }
            }
            .padding(18)
        }
        .frame(minWidth: 380, idealWidth: 440, maxWidth: 480)
        .chevronWorkspace()
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1)
        }
        .confirmationDialog("Platnosť podpisu sa nedá zistiť", isPresented: $confirmingUndetermined,
                            titleVisibility: .visible) {
            Button("Pokračovať aj tak") { store.confirmUndetermined() }
            Button("Zrušiť", role: .cancel) {}
        } message: {
            Text(undeterminedMessage)
        }
    }

    private var undeterminedMessage: String {
        guard case .needsConfirmation(let list) = store.e2eDecision else { return "" }
        return list.map { authorization in
            let reason = DSSSubIndicationText.trimmedSentence(authorization.reason ?? "dôvod overenie neuviedlo")
            return "Podpis \(authorization.signerName) sa nepodarilo overiť: \(reason)."
        }.joined(separator: " ") + " Do doložky aj záznamu sa zapíše „nie je možné zistiť“."
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Overenie podpisov klienta", systemImage: "checkmark.seal")
                .labelStyle(ChevronSectionLabelStyle())
            Text("Platnosť autorizácie a časovej pečiatky pôvodného dokumentu (§ 36 ods. 4 písm. a) a b) zákona č. 305/2013 Z. z.).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var verifyingCard: some View {
        HStack(alignment: .top, spacing: 12) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text("Overujem podpisy voči dôveryhodným zoznamom EÚ")
                    .font(.callout.weight(.medium))
                Text("Kontrolujem certifikáty, ich odvolanie a časové pečiatky a či je PDF platné PDF/A. Prvé overenie po spustení aplikácie môže trvať do minúty.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(padding: 14)
    }

    /// The one-sentence verdict the step leads with, above the gate's own card.
    @ViewBuilder
    private func verdictLine(_ original: ElectronicOriginal) -> some View {
        if let verdict = ZakoVerificationPresentation.verdict(
            decision: store.e2eDecision, authorizations: original.authorizations,
            undeterminedConfirmed: store.undeterminedConfirmed,
            recordFirstRefused: store.e2eRecordFirstRefusal != nil) {
            Label {
                Text(verdict.sentence)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: ZakoNotice.symbol(for: verdict.tone))
                    .foregroundStyle(ZakoNotice.color(for: verdict.tone))
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// One line that says whether the conversion may go on, in the gate's own words.
    @ViewBuilder
    private func verdictCard(_ original: ElectronicOriginal) -> some View {
        if !ZakoVerificationPresentation.showsGateCard(decision: store.e2eDecision,
                                                       recordFirstRefused: store.e2eRecordFirstRefusal != nil) {
            // The verdict line above already says that everything is valid: no second card
            // repeating it, only what happens with the facts.
            Text(ZakoVerificationPresentation.recordedFactsNote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if let refusal = store.e2eRecordFirstRefusal {
            ZakoNotice(title: "Konverziu nemožno vykonať postupom od 1. 1. 2027", message: refusal, tone: .failure)
        } else {
            decisionCard(original)
        }
    }

    @ViewBuilder
    private func decisionCard(_ original: ElectronicOriginal) -> some View {
        switch store.e2eDecision {
        case .blocked(let reason):
            ZakoNotice(title: "Konverziu nemožno vykonať", message: reason, tone: .failure)
        case .needsConfirmation:
            VStack(alignment: .leading, spacing: 10) {
                ZakoNotice(title: "Platnosť niektorého podpisu sa nedá zistiť", message: undeterminedMessage,
                           tone: .warning)
                if store.undeterminedConfirmed {
                    Label("Potvrdené: do doložky aj záznamu sa zapíše „nie je možné zistiť“.", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Pokračovať aj tak…") { confirmingUndetermined = true }
                }
            }
        case .ready, .none:
            EmptyView()
        }
    }

    private func authorizationsSection(_ original: ElectronicOriginal) -> some View {
        ZakoSection(title: original.authorizations.count == 1 ? "Podpis" : "Podpisy a pečate",
                    symbol: "signature") {
            // By position: the same signed PDF placed twice in a container repeats its signature id.
            ForEach(Array(original.authorizations.enumerated()), id: \.offset) { index, authorization in
                if index > 0 { Divider() }
                authorizationRow(authorization, showsDocument: original.documents.count > 1,
                                 fileName: authorization.fileEntryName.flatMap { entry in
                                     original.files.first { $0.entryName == entry }?.displayName
                                 })
            }
        }
    }

    private func detailExpansion(_ key: String) -> Binding<Bool> {
        Binding(get: { expandedDetails.contains(key) },
                set: { open in
                    if open { expandedDetails.insert(key) } else { expandedDetails.remove(key) }
                })
    }

    private func authorizationRow(_ authorization: ElectronicOriginal.Authorization, showsDocument: Bool,
                                  fileName: String? = nil) -> some View {
        SignatureRowView(model: SignatureRowModel(authorization: authorization, fileName: fileName,
                                                  showsDocuments: showsDocument),
                         density: .regular,
                         detailExpanded: detailExpansion(ZakoVerificationView.detailKey(authorization)))
    }

    /// The files of a container with several files, in the order the new document joins them.
    /// The advocate reorders them by dragging or with the buttons (keyboard and VoiceOver).
    private func filesSection(_ original: ElectronicOriginal) -> some View {
        let rows = ZakoVerificationPresentation.FileRows(original)
        return ZakoSection(title: "Súbory v kontajneri", symbol: "doc.on.doc") {
            Text("V tomto poradí sa súbory spoja do nového dokumentu a v tomto poradí ich uvedie doložka aj záznam.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(Array(original.files.enumerated()), id: \.element.entryName) { index, file in
                    fileRow(file, index: index, count: original.files.count, rows: rows)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            fileRowHeights[file.entryName] = height
                        }
                        .listRowInsets(EdgeInsets(top: Self.fileRowPadding, leading: 0,
                                                  bottom: Self.fileRowPadding, trailing: 0))
                        .listRowBackground(Color.clear)
                }
                .onMove { source, destination in
                    store.moveE2EFile(from: source, to: destination)
                }
                .moveDisabled(store.isAuthorizing)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .frame(height: original.files.reduce(0) { total, file in
                total + (fileRowHeights[file.entryName] ?? Self.estimatedFileRowHeight) + 2 * Self.fileRowPadding + 1
            })
        }
    }

    private static let fileRowPadding: CGFloat = 6
    private static let estimatedFileRowHeight: CGFloat = 110

    private func fileRow(_ file: ElectronicOriginal.File, index: Int, count: Int,
                         rows: ZakoVerificationPresentation.FileRows) -> some View {
        let containerSigners = rows.containerSigners(for: file)
        let nested = rows.nestedSignatures(for: file)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(index + 1).")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Image(systemName: file.kind == .pdf ? "doc.richtext" : "photo")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(file.displayName)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file.entryName)
                Spacer(minLength: 8)
                Button {
                    store.moveE2EFile(from: IndexSet(integer: index), to: index - 1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0 || store.isAuthorizing)
                .help("Posunúť vyššie")
                .accessibilityLabel("Posunúť vyššie")
                Button {
                    store.moveE2EFile(from: IndexSet(integer: index), to: index + 2)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .disabled(index == count - 1 || store.isAuthorizing)
                .help("Posunúť nižšie")
                .accessibilityLabel("Posunúť nižšie")
            }
            Group {
                Text(rows.facts(for: file))
                if !containerSigners.isEmpty {
                    Text("Podpis kontajnera: \(containerSigners.joined(separator: ", "))")
                }
                if !file.embeddedFileNames.isEmpty {
                    Text("Prílohy v PDF sa do nového dokumentu neprenesú: \(file.embeddedFileNames.joined(separator: ", ")).")
                }
                if !file.changedAfterSignature.isEmpty {
                    Text("Po podpise PAdES boli v súbore zmeny (\(file.changedAfterSignature.map(ElectronicOriginal.changeLabel).joined(separator: ", "))); celý súbor pokrýva podpis kontajnera.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 24)
            ForEach(Array(nested.enumerated()), id: \.offset) { _, authorization in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: icon(authorization.state))
                        .foregroundStyle(tint(authorization.state))
                        .accessibilityHidden(true)
                    Text("\(authorization.signerName) · \(authorization.state.rawValue) · \(authorization.documentNames.joined(separator: ", "))")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .padding(.leading, 40)
                .accessibilityElement(children: .combine)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Druh dokumentu")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Druh dokumentu", text: documentTypeBinding(file.entryName),
                          prompt: Text(E2EAttestationFormView.documentKinds.last ?? ""))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .labelsHidden()
                    .frame(maxWidth: 200)
                Menu {
                    ForEach(E2EAttestationFormView.documentKinds, id: \.self) { kind in
                        Button(kind) { documentTypeBinding(file.entryName).wrappedValue = kind }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Vybrať druh dokumentu")
                .accessibilityLabel("Vybrať druh dokumentu pre \(file.displayName)")
            }
            .padding(.leading, 24)
            .disabled(store.isAuthorizing)
        }
        .padding(.vertical, 2)
    }

    /// The record's `OriginalDocumentType` of one file. Every file gets an explicit value when the
    /// file list is built, so there is no hidden fallback to another field.
    private func documentTypeBinding(_ entryName: String) -> Binding<String> {
        Binding(
            get: { store.attestation.originalDocumentTypeLabels[entryName] ?? "" },
            set: { value in
                if value.trimmingCharacters(in: .whitespaces).isEmpty {
                    store.attestation.originalDocumentTypeLabels.removeValue(forKey: entryName)
                } else {
                    store.attestation.originalDocumentTypeLabels[entryName] = value
                }
            })
    }

    private func documentSection(_ original: ElectronicOriginal) -> some View {
        ZakoSection(title: "Pôvodný dokument", symbol: "doc.text") {
            ForEach(original.documents, id: \.name) { document in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(document.name) · \(document.formatOther ?? document.format.skName)")
                        .font(.callout)
                    Text("SHA-256 \(document.sha256.map { String(format: "%02x", $0) }.joined())")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(document.sha256.map { String(format: "%02x", $0) }.joined())
                }
            }
        }
    }

    /// What the new document will be, beside the client output it is delivered in.
    private func newDocumentSection(_ original: ElectronicOriginal) -> some View {
        ZakoSection(title: "Nový dokument", symbol: "doc.badge.gearshape") {
            // The output is chosen at authorization (the header shows no chip before it), so this
            // names the remembered choice the note below follows, not a decision.
            if let output = ZakoConversionHeaderModel.outputChip(for: store.settings.zakoClientOutput) {
                Text("Výstup pre klienta zvolíte pri autorizácii (naposledy: \(output)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let note = ZakoVerificationPresentation.newDocumentNote(plan: original.plan,
                                                                    output: store.settings.zakoClientOutput)
            Label(note.text, systemImage: note.symbol)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var qualifiedSection: some View {
        let services = store.settings.qualifiedValidationServices
        if store.e2eNeedsQualifiedReport || !services.isEmpty {
            ZakoSection(title: "Kvalifikovaná služba validácie", symbol: "checkmark.shield") {
                Text(store.e2eNeedsQualifiedReport
                     ? "V ostrej evidencii treba podpisy klienta overiť aj kvalifikovanou službou validácie (§ 3 ods. 4 vyhlášky č. 70/2021 Z. z.) a pripojiť jej zapečatený výsledok."
                     : "Výsledok kvalifikovanej služby validácie môžete pripojiť aj v testovacej evidencii.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if services.isEmpty {
                    OpenSettingsButton(section: .clientValidation) { Text("Pridať službu v Nastaveniach…") }
                        .buttonStyle(.link)
                        .help("Nastavenia, Zaručená konverzia, Overenie podpisov klienta")
                }
                ForEach(services) { service in
                    if let portal = service.portalURL {
                        Button {
                            NSWorkspace.shared.open(portal)
                        } label: {
                            Label("Otvoriť portál služby \(service.name)", systemImage: "safari")
                        }
                        .buttonStyle(.link)
                    }
                }
                Button {
                    attachReport()
                } label: {
                    Label("Pripojiť výsledok validácie…", systemImage: "paperclip")
                }
                if let report = store.qualifiedReport {
                    Label("\(report.fileName) · pečať: \(report.sealSubject)", systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    if report.binding == .needsConfirmation {
                        Toggle("Výsledok sa týka tohto dokumentu", isOn: $store.qualifiedReportConfirmed)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }
                }
                if let error = store.qualifiedReportError {
                    ZakoNotice(title: "Výsledok validácie nemožno použiť", message: error, tone: .warning)
                }
            }
        }
    }

    private func icon(_ state: ElectronicOriginal.ValidityState) -> String {
        switch state {
        case .valid: return "checkmark.seal.fill"
        case .invalid: return "xmark.seal.fill"
        case .undetermined: return "questionmark.diamond.fill"
        }
    }

    private func tint(_ state: ElectronicOriginal.ValidityState) -> Color {
        switch state {
        case .valid: return .green
        case .invalid: return .red
        case .undetermined: return .orange
        }
    }

    private func attachReport() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Vyberte zapečatený výsledok kvalifikovanej služby validácie (PDF, XML alebo ASiC)."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await store.attachQualifiedReport(at: url) }
        }
    }
}

/// A short titled message in the ZaKo screens: success, warning or failure, with its symbol.
struct ZakoNotice: View {
    enum Tone { case success, info, warning, failure }
    let title: String
    let message: String
    let tone: Tone

    private var color: Color { Self.color(for: tone) }
    private var symbol: String { Self.symbol(for: tone) }

    static func color(for tone: Tone) -> Color {
        switch tone {
        case .success: return .green
        case .info: return .blue
        case .warning: return .orange
        case .failure: return .red
        }
    }

    static func symbol(for tone: Tone) -> String {
        switch tone {
        case .success: return "checkmark.seal.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failure: return "xmark.octagon.fill"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// E→E step 3: what the advocate adds to the clause and record, laid out like the P→E clause
/// form, with a live preview of the E→E clause beside it.
struct E2EAttestationFormView: View {
    @Bindable var store: ZakoSessionStore
    @State private var availableWidth: CGFloat = .infinity

    static let documentKinds = ["Zmluva", "Plná moc", "Rozsudok", "Osvedčenie", "Rozhodnutie", "Iný dokument"]

    private var previewFits: Bool {
        MacOS27Layout.showsClausePreview(availableWidth: availableWidth)
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: 0)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            HStack(spacing: 0) {
                ScrollView {
                    formContent
                        .padding(18)
                }
                .frame(minWidth: MacOS27Layout.clauseFormMinimumWidth, maxWidth: .infinity)

                if previewFits {
                    clausePreview
                        .frame(minWidth: MacOS27Layout.clausePreviewMinimumWidth, idealWidth: 380, maxWidth: 440)
                }
            }

            StickyActionBar {
                Button {
                    store.step = .verification
                } label: {
                    Label("Späť na overenie", systemImage: "chevron.left")
                }
                .controlSize(.large)

                Spacer()

                if let missing = missingSummary {
                    Text(missing)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Button {
                    store.step = .authorize
                    Task { await store.refreshIdentities() }
                } label: {
                    HStack(spacing: 6) {
                        Text("Pokračovať na autorizáciu")
                        Image(systemName: "chevron.right")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!store.e2eReadyToAuthorize)
            }
        }
        .onAppear {
            if store.attestation.originalDocumentTypeLabel.trimmingCharacters(in: .whitespaces).isEmpty {
                store.attestation.originalDocumentTypeLabel = "Iný dokument"
            }
        }
    }

    private var commonDocumentTypePicker: some View {
        Picker("Druh dokumentu", selection: $store.attestation.originalDocumentTypeLabel) {
            ForEach(Self.documentKinds, id: \.self) { Text($0) }
            if !Self.documentKinds.contains(store.attestation.originalDocumentTypeLabel),
               !store.attestation.originalDocumentTypeLabel.isEmpty {
                Text(store.attestation.originalDocumentTypeLabel).tag(store.attestation.originalDocumentTypeLabel)
            }
        }
        .labelsHidden()
        .frame(maxWidth: 260, alignment: .leading)
    }

    /// What still keeps "Pokračovať" off, said beside it.
    private var missingSummary: String? {
        var missing: [String] = []
        if !store.e2eDocumentTypesFilled
            || store.attestation.originalDocumentTypeLabel.trimmingCharacters(in: .whitespaces).isEmpty {
            missing.append("druh dokumentu")
        }
        if store.attestation.newDocumentName.trimmingCharacters(in: .whitespaces).isEmpty { missing.append("názov nového dokumentu") }
        if store.attestation.performingPerson.fullName.trimmingCharacters(in: .whitespaces).isEmpty { missing.append("meno a priezvisko") }
        return missing.isEmpty ? nil : "Doplňte: " + missing.joined(separator: ", ")
    }

    private var formContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Osvedčovacia doložka zaručenej konverzie", systemImage: "building.columns.fill")
                    .labelStyle(ChevronSectionLabelStyle())
                Spacer()
                Button {
                    store.saveProfileFromForm()
                } label: {
                    Label("Uložiť do profilu advokáta", systemImage: "person.crop.circle.badge.checkmark")
                }
                .controlSize(.small)
                .help("Uloží údaje osoby vykonávajúcej konverziu ako profil advokáta")
            }

            ZakoSection(title: "Pôvodný elektronický dokument", symbol: "doc.text") {
                LabeledRow(label: "Súbor") {
                    Text(store.attestation.originalDocumentName)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(store.attestation.originalDocumentName)
                }
                let fileTypes = store.e2eFileDocumentTypes
                if fileTypes.isEmpty {
                    LabeledRow(label: "Druh dokumentu") {
                        VStack(alignment: .leading, spacing: 4) {
                            commonDocumentTypePicker
                            Text("Druh pôvodného dokumentu sa zapíše do záznamu, nie do doložky.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    LabeledRow(label: "Druh dokumentu") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("podľa súborov (\(fileTypes.map { $0.type.isEmpty ? "nevyplnené" : $0.type }.joined(separator: ", ")))")
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Upraviť v overení") { store.step = .verification }
                                .controlSize(.small)
                                .help("Druh dokumentu sa určuje pri každom súbore v časti „Súbory v kontajneri“.")
                        }
                    }
                    if store.expectedRegimeNow == .recordFirst {
                        LabeledRow(label: "Druh nového dokumentu") {
                            VStack(alignment: .leading, spacing: 4) {
                                commonDocumentTypePicker
                                Text("Zapíše sa do záznamu o konverzii ako druh nového dokumentu.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                LabeledRow(label: "Podpisy") {
                    Text(signaturesLine)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ZakoSection(title: "Novovzniknutý elektronický dokument", symbol: "doc.badge.gearshape") {
                LabeledRow(label: "Názov nového dokumentu") {
                    TextField("Názov výstupného súboru", text: $store.attestation.newDocumentName)
                        .textFieldStyle(.roundedBorder)
                }
                LabeledRow(label: "Formát") {
                    Text(newDocumentLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ZakoSection(title: "Osoba vykonávajúca konverziu", symbol: "person.crop.circle.badge.checkmark") {
                LabeledRow(label: "Meno a priezvisko") {
                    TextField("JUDr. Meno Priezvisko", text: $store.attestation.performingPerson.fullName)
                        .textFieldStyle(.roundedBorder)
                }
                LabeledRow(label: "Funkcia") {
                    TextField("advokát", text: $store.attestation.performingPerson.position)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                }
                LabeledRow(label: "Advokátska kancelária") {
                    TextField("Názov kancelárie", text: $store.attestation.performingPerson.officeName)
                        .textFieldStyle(.roundedBorder)
                }
                LabeledRow(label: "Evidenčné číslo advokáta (SAK)") {
                    TextField("napr. 1234", text: $store.attestation.performingPerson.registrationNumber)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                }
                LabeledRow(label: "IČO kancelárie") {
                    TextField("8 alebo 12 číslic", text: $store.attestation.performingPerson.ico)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                }
            }

            ZakoSection(title: "Evidencia záznamov o konverzii (CEZZK)", symbol: "number.square") {
                LabeledRow(label: "Evidenčné číslo z EZZK") {
                    Text(store.attestation.evidenceNumber ?? "pridelí sa pri autorizácii")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text("EZZK pridelí číslo pri autorizácii, až keď sú doložka aj záznam skontrolované podľa oficiálnych formulárov.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var signaturesLine: String {
        guard let original = store.electronicOriginal else { return "neoverené" }
        let names = original.authorizations.map(\.signerName).joined(separator: ", ")
        let valid = original.authorizations.allSatisfy { $0.state == .valid }
        return "\(original.authorizations.count) · \(names)" + (valid ? " · platné" : "")
    }

    private var newDocumentLine: String {
        switch store.electronicOriginal?.plan {
        case .keep(let format, let other):
            return ZakoVerificationPresentation.keptDocumentLine(formatName: other ?? format.skName,
                                                                 output: store.settings.zakoClientOutput)
        case .convert: return ZakoVerificationPresentation.convertedDocumentLine(output: store.settings.zakoClientOutput)
        case .none: return ""
        }
    }

    private var clausePreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Živý náhľad doložky", systemImage: "doc.plaintext")
                    .labelStyle(ChevronSectionLabelStyle())
                Spacer()
                Text("§ 35 ods. 1 písm. c)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "building.columns.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.accentColor.opacity(0.85))
                        .frame(maxWidth: .infinity)
                    Text("OSVEDČOVACIA DOLOŽKA")
                        .font(.system(size: 11, weight: .bold, design: .serif))
                        .frame(maxWidth: .infinity)
                    Text("Osvedčujem, že tento elektronický dokument vznikol zaručenou konverziou ako elektronická podoba pôvodného dokumentu v elektronickej forme v súlade s § 35 ods. 1 písm. c) zákona č. 305/2013 Z. z.")
                        .font(.system(size: 10, design: .serif))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider()
                    previewRow("Pôvodný dokument", store.electronicOriginal?.documents.map(\.name).joined(separator: ", ") ?? "")
                    ForEach(Array((store.electronicOriginal?.authorizations ?? []).enumerated()), id: \.offset) { _, authorization in
                        previewRow("Autorizácia", "\(authorization.type.skName), \(authorization.personID), \(authorization.state.rawValue)"
                                   + (authorization.timestamp.map { ", časová pečiatka \(E2EDateText.string($0.created))" } ?? ""))
                    }
                    previewRow("Nový dokument", store.attestation.newDocumentName)
                    previewRow("Evidenčné číslo", store.attestation.evidenceNumber ?? "pridelí sa pri autorizácii")
                    previewRow("Konverziu vykonal", store.attestation.performingPerson.clausePreviewLine)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )
            }
        }
        .padding(16)
        .chevronWorkspace()
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1)
        }
    }

    private func previewRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label + ":")
                .font(.system(size: 10, design: .serif))
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "doplňte" : value)
                .font(.system(size: 10, weight: .semibold, design: .serif))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Wording of the verification screen for the new document. With the one-PDF output every original
/// becomes a new PDF/A-3 with the clause attached; with the container a valid PDF/A original stays
/// unchanged and any other becomes a PDF/A-2b.
enum ZakoVerificationPresentation {
    /// One display snapshot for the current verification, rebuilt when the inspector changes.
    struct FileRows {
        private var coverage: [(names: Set<String>, signers: [String])] = []
        private var nestedByEntry: [String: [ElectronicOriginal.Authorization]] = [:]
        private var formatByEntry: [String: String] = [:]
        private var pagesByEntry: [String: Int] = [:]

        init(_ original: ElectronicOriginal) {
            // Adjacent container signatures often cover exactly the same files. Share
            // their membership set but keep each signer in the original display order.
            var previous: [String]?
            for authorization in original.authorizations {
                if let entry = authorization.fileEntryName {
                    nestedByEntry[entry, default: []].append(authorization)
                } else if let last = coverage.indices.last, previous == authorization.documentNames {
                    coverage[last].signers.append(authorization.signerName)
                } else {
                    previous = authorization.documentNames
                    coverage.append((Set(authorization.documentNames), [authorization.signerName]))
                }
            }
            // Use the last revision's format and the first matching object's page count, even if nil.
            for document in original.documents {
                if let entry = document.fileEntryName {
                    formatByEntry[entry] = document.formatOther ?? document.format.skName
                }
            }
            for object in (original.evidence.pdf?.dataObjects ?? []).reversed() {
                pagesByEntry[object.name] = object.pages
            }
        }

        func containerSigners(for file: ElectronicOriginal.File) -> [String] {
            guard let name = file.documentNames.last else { return [] }
            return coverage.flatMap { $0.names.contains(name) ? $0.signers : [] }
        }

        func nestedSignatures(for file: ElectronicOriginal.File) -> [ElectronicOriginal.Authorization] {
            nestedByEntry[file.entryName] ?? []
        }

        func facts(for file: ElectronicOriginal.File) -> String {
            let format = formatByEntry[file.entryName] ?? "PDF"
            switch file.kind {
            case .png, .jpeg:
                return "\(format) · Obrázok"
            default:
                return pagesByEntry[file.entryName].map { "\(format) · \(pageCount($0))" } ?? format
            }
        }
    }

    /// "1 strana", "2 strany", "5 strán".
    static func pageCount(_ count: Int) -> String {
        switch count {
        case 1: return "1 strana"
        case 2...4: return "\(count) strany"
        default: return "\(count) strán"
        }
    }

    /// The one sentence the verification step leads with, from the gate's decision: the same
    /// order as `E2EVerificationGate` (trusted list, invalid signature, invalid timestamp,
    /// undetermined) with the 2027 refusal first, as the card beneath it. Nil before a decision.
    struct Verdict: Equatable {
        let sentence: String
        let tone: ZakoNotice.Tone
    }

    static let recordedFactsNote =
        "Údaje o podpisoch, ich overení a časových pečiatkach sa zapíšu do doložky aj záznamu."

    /// Whether the gate shows a card of its own under the verdict line: only for a refusal, a
    /// warning or a confirmation. When everything is valid the verdict line says it alone.
    static func showsGateCard(decision: E2EVerificationGate.Decision?, recordFirstRefused: Bool) -> Bool {
        if recordFirstRefused, decision != nil { return true }
        switch decision {
        case .blocked, .needsConfirmation: return true
        case .ready, .none: return false
        }
    }

    static func verdict(decision: E2EVerificationGate.Decision?,
                        authorizations: [ElectronicOriginal.Authorization],
                        undeterminedConfirmed: Bool, recordFirstRefused: Bool) -> Verdict? {
        guard let decision else { return nil }
        if recordFirstRefused {
            return Verdict(sentence: "Konverziu nemožno vykonať postupom od 1. 1. 2027.", tone: .failure)
        }
        let total = authorizations.count
        switch decision {
        case .blocked:
            if authorizations.contains(where: \.trustedListUnavailable) {
                return Verdict(sentence: "Overenie sa nedokončilo: konverziu zatiaľ nemožno vykonať.", tone: .failure)
            }
            let invalid = authorizations.filter { $0.state == .invalid }.count
            if invalid > 0 {
                let subject = invalid > 1 ? "Niektoré podpisy nie sú platné"
                    : total == 1 ? "Podpis nie je platný" : "Jeden podpis nie je platný"
                return Verdict(sentence: "\(subject): konverziu nemožno vykonať.", tone: .failure)
            }
            if authorizations.contains(where: { $0.timestamp?.state == .invalid }) {
                return Verdict(sentence: "Časová pečiatka podpisu nie je platná: konverziu nemožno vykonať.",
                               tone: .failure)
            }
            return Verdict(sentence: "Konverziu nemožno vykonať.", tone: .failure)
        case .needsConfirmation(let list):
            let subject = list.count == 1
                ? (total == 1 ? "Podpis" : "Jeden podpis")
                : "\(list.count) \(list.count < 5 ? "podpisy" : "podpisov")"
            let tail = undeterminedConfirmed ? "pokračovanie ste potvrdili." : "potvrďte, že chcete pokračovať."
            return Verdict(sentence: "\(subject) nie je možné overiť: \(tail)", tone: .warning)
        case .ready:
            let timestamped = authorizations.contains { $0.timestamp != nil }
            let sentence: String
            if total == 1 {
                sentence = timestamped ? "Podpis aj jeho časová pečiatka sú platné." : "Podpis je platný."
            } else {
                sentence = timestamped ? "Všetky podpisy a časové pečiatky sú platné." : "Všetky podpisy sú platné."
            }
            return Verdict(sentence: sentence, tone: .success)
        }
    }

    /// The note of the "Nový dokument" section: what the new document becomes for the remembered
    /// client output. The one PDF always converts (pages appended after the client's signatures
    /// would leave them changed), so it says PDF/A-3 with the clause whatever the original is;
    /// the container keeps a PDF/A original unchanged and converts anything else to PDF/A-2b.
    struct NewDocumentNote: Equatable {
        let text: String
        let symbol: String
    }

    static func newDocumentNote(plan: ElectronicOriginal.NewDocumentPlan,
                                output: AppSettings.ZakoClientOutput) -> NewDocumentNote {
        switch plan {
        case .keep:
            return NewDocumentNote(text: keepNote(output: output),
                                   symbol: output == .singlePDF ? "doc.badge.arrow.up" : "doc.on.doc")
        case .convert(let reason):
            return NewDocumentNote(text: convertNote(reason: reason, output: output), symbol: "doc.badge.arrow.up")
        }
    }

    static let signaturesRecordedNote = "Podpisy klienta zostanú zapísané v doložke."

    static func convertNote(reason: String, output: AppSettings.ZakoClientOutput) -> String {
        output == .singlePDF
            ? singlePDFNote
            : "\(reason), preto vznikne \(convertedDocumentLine(output: output)). \(signaturesRecordedNote)"
    }

    /// The one PDF, for a PDF/A original and any other alike.
    static let singlePDFNote =
        "Pri výstupe ako jeden PDF vznikne nový PDF/A-3 s pripojenou doložkou. \(signaturesRecordedNote)"

    static func convertedDocumentLine(output: AppSettings.ZakoClientOutput) -> String {
        output == .singlePDF ? "nový PDF/A-3 s doložkou" : "nový PDF/A-2b"
    }

    static func keepNote(output: AppSettings.ZakoClientOutput) -> String {
        output == .singlePDF
            ? singlePDFNote
            : "Zostáva nezmenený aj s podpismi klienta: je to PDF/A bez príloh."
    }

    static func keptDocumentLine(formatName: String, output: AppSettings.ZakoClientOutput) -> String {
        output == .singlePDF ? "nový PDF/A-3 s doložkou" : "\(formatName), nezmenený s podpismi klienta"
    }
}
