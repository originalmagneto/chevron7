// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import SwiftUI

struct SigningSettingsPane: View {
    @Bindable var settingsStore: AppSettingsStore
    @Environment(\.settingsReadDeviceStatus) private var readDeviceStatus
    @State private var newTSAURL = ""
    @State private var tsaTestStatus: String?
    @State private var tsaTestFailed = false
    @State private var isTestingTSA = false
    /// Identifies the TSA test whose result may still be shown; a change of server invalidates it.
    @State private var tsaTestToken = UUID()
    @State private var tsaToDelete: String?

    var body: some View {
        let settings = settingsStore.settings
        SettingsPaneForm(pane: .signing, pills: SettingsStatus.signing(settings)) {
            SignatureLibrarySection(store: readDeviceStatus ? SignatureAssetStore() : nil)

            SettingsGroup(section: .timestamp) {
                Picker("Časovú pečiatku vydáva", selection: $settingsStore.settings.selectedTSAURL) {
                    ForEach(settings.availableTSAServers) { server in
                        Text(server.name).tag(server.url)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if settings.activeTSAQualificationIsUnverified {
                        Label(TimestampAuthority.unverifiedQualificationWarning,
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    if TimestampAuthority.isUnseenInXAdES(settings.activeTSA.url) {
                        Label(TimestampAuthority.xadesSubstitutionNote, systemImage: "info.circle")
                        Label(TimestampAuthority.bosaTermsNote, systemImage: "info.circle")
                    } else if TimestampAuthority.isSectigoQualified(settings.activeTSA.url) {
                        Text(TimestampAuthority.batchSubstitutionNote)
                    }
                    Text("Zaručená konverzia pri podpise kartou používa časovú pečiatku len od Sectigo.")
                }
            }

            SettingsGroup(section: .pdfa) {
                Picker("Spôsob prevodu", selection: $settingsStore.settings.pdfaMode) {
                    ForEach(PDFAConversionMode.allCases, id: \.self) { mode in
                        Text(mode.settingsTitle).tag(mode)
                    }
                }
            } footer: {
                Text("Zachovať text je vhodné pre väčšinu dokumentov. Prevod na obrázky (200 dpi) pomôže pri problematických skenoch. Oba spôsoby spĺňajú PDF/A-2b.")
            }

            SettingsGroup(section: .documentChoices) {
                LabeledContent("Formát, vizuálna pečiatka a certifikát", value: "Podľa posledného podpisu")
            } footer: {
                Text("Meníte ich pri podpisovaní, v paneli vpravo od dokumentu. Chevron7 si ich zapamätá.")
            }

            SettingsDetails(pane: .signing, isChanged: SettingsAdvancedState.signingIsActive(settings)) {
                connectionSection
                customTimestampsSection
            }
        }
        .onChange(of: settingsStore.settings.selectedTSAURL) {
            tsaTestToken = UUID()
            tsaTestStatus = nil
            tsaTestFailed = false
            isTestingTSA = false
        }
        .confirmationDialog("Odstrániť túto službu časovej pečiatky?",
                            isPresented: Binding(get: { tsaToDelete != nil },
                                                 set: { if !$0 { tsaToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Odstrániť službu", role: .destructive) { deleteTSA() }
            Button("Zrušiť", role: .cancel) { tsaToDelete = nil }
        } message: {
            Text("Zmizne zo zoznamu vlastných služieb. Ak je vybratá, Chevron7 sa vráti k Sectigo.")
        }
    }

    private var connectionSection: some View {
        SettingsGroup(section: .timestampConnection) {
            LabeledContent("Adresa") {
                Text(settingsStore.settings.activeTSA.url)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack {
                Button {
                    testTSAConnection()
                } label: {
                    if isTestingTSA {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Otestovať spojenie")
                    }
                }
                .disabled(isTestingTSA || settingsStore.settings.selectedTSAURL.isEmpty)
                Spacer()
                if let tsaTestStatus {
                    if tsaTestFailed {
                        InlineError(message: tsaTestStatus)
                    } else {
                        Label(tsaTestStatus, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }
        }
    }

    private var customTimestampsSection: some View {
        SettingsGroup(section: .customTimestamps) {
            ForEach(settingsStore.settings.customTSAServers, id: \.self) { server in
                HStack {
                    Image(systemName: "globe").foregroundStyle(.secondary)
                    Text(server).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button(role: .destructive) {
                        tsaToDelete = server
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Odstrániť službu \(server)")
                }
            }
            HStack {
                TextField("Nová služba", text: $newTSAURL, prompt: Text(verbatim: "https://vlastna-tsa.sk/tsp"))
                Button("Pridať") { addTSA() }
                    .disabled(newTSAURL.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } footer: {
            Text("Pridanú službu potom vyberte hore v časti Časová pečiatka.")
        }
    }

    private func addTSA() {
        let trimmed = newTSAURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !settingsStore.settings.customTSAServers.contains(trimmed) else { return }
        settingsStore.settings.customTSAServers.append(trimmed)
        newTSAURL = ""
    }

    private func deleteTSA() {
        guard let server = tsaToDelete else { return }
        settingsStore.settings.customTSAServers.removeAll { $0 == server }
        if settingsStore.settings.selectedTSAURL == server {
            settingsStore.settings.selectedTSAURL = TimestampAuthority.defaultURL
        }
        tsaToDelete = nil
    }

    private func testTSAConnection() {
        isTestingTSA = true
        tsaTestStatus = nil
        let token = UUID()
        tsaTestToken = token
        let urlString = settingsStore.settings.selectedTSAURL
        Task { @MainActor in
            // A result counts only while the tested server is still the selected one.
            @MainActor func finish(failed: Bool, message: String) {
                guard tsaTestToken == token, settingsStore.settings.selectedTSAURL == urlString else { return }
                tsaTestFailed = failed
                tsaTestStatus = message
                isTestingTSA = false
            }
            guard let url = URL(string: urlString), url.scheme != nil else {
                finish(failed: true, message: "Neplatná adresa služby.")
                return
            }
            do {
                let reply = try await RFC3161TimestampClient()
                    .requestToken(for: Data("chevron7-tsa-connectivity-test".utf8), tsaURL: url, fallbacks: [])
                if let time = reply.genTime {
                    finish(failed: false,
                           message: "Pečiatka prijatá (\(AttestationClauseGenerator.isoFormatter.string(from: time)))")
                } else {
                    finish(failed: false, message: "Pečiatka prijatá (\(reply.token.count) B).")
                }
            } catch {
                finish(failed: true, message: error.localizedDescription)
            }
        }
    }
}

extension PDFAConversionMode {
    /// Raw values are stored, so only this label may change.
    var settingsTitle: String {
        switch self {
        case .vectorPreserving: "Zachovať text"
        case .rasterGuaranteed: "Previesť na obrázky"
        }
    }
}
