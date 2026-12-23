// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import SwiftUI

struct SigningSettingsPane: View {
    @Bindable var settingsStore: AppSettingsStore
    @Environment(\.openWindow) private var openWindow
    let showAdvanced: Bool
    @State private var newTSAURL = ""
    @State private var tsaTestStatus: String?
    @State private var tsaTestFailed = false
    @State private var isTestingTSA = false
    /// Identifies the TSA test whose result may still be shown; a change of server invalidates it.
    @State private var tsaTestToken = UUID()
    @State private var tsaToDelete: String?

    var body: some View {
        let settings = settingsStore.settings
        let customActive = SettingsAdvancedState.customTSAIsActive(settings)
        SettingsPaneForm(pane: .signing, pills: SettingsStatus.signing(settings)) {
            if PhoneSync.isAvailable {
                Section {
                    Button("Moje podpisy…", systemImage: "signature") { openWindow(id: MacInkLibraryView.windowID) }
                } footer: {
                    Text("Spravujte grafické podpisy a ich synchronizáciu s iPhonom aj bez otvoreného PDF.")
                }
            }

            Section {
                Picker("Aktívna TSA", selection: $settingsStore.settings.selectedTSAURL) {
                    ForEach(settings.availableTSAServers) { server in
                        Text(server.name).tag(server.url)
                    }
                }
                LabeledContent("Adresa") {
                    Text(settings.activeTSA.url)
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
                            Label("Otestovať spojenie", systemImage: "bolt.horizontal.circle")
                        }
                    }
                    .disabled(isTestingTSA || settings.selectedTSAURL.isEmpty)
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
            } header: {
                Label("Časová pečiatka", systemImage: "clock.badge.checkmark")
                    .labelStyle(ChevronSectionLabelStyle())
            } footer: {
                if settings.activeTSAQualificationIsUnverified {
                    Label(TimestampAuthority.unverifiedQualificationWarning,
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if TimestampAuthority.isUnseenInXAdES(settings.activeTSA.url) {
                    Label(TimestampAuthority.xadesSubstitutionNote, systemImage: "info.circle")
                    Label(TimestampAuthority.bosaTermsNote, systemImage: "info.circle")
                }
            }

            Section {
                Picker("Režim PDF/A", selection: $settingsStore.settings.pdfaMode) {
                    ForEach(PDFAConversionMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Label("PDF/A", systemImage: "doc.badge.gearshape")
                    .labelStyle(ChevronSectionLabelStyle())
            } footer: {
                Text("Vektorová konverzia zachováva textovú vrstvu; rasterizovaná garancia (200 dpi) vyrovná problematické skeny. Obe spĺňajú PDF/A-2b.")
            }

            if showAdvanced || customActive {
                Section {
                    ForEach(settings.customTSAServers, id: \.self) { server in
                        HStack {
                            Image(systemName: "globe").foregroundStyle(.secondary)
                            Text(server).font(.callout.monospaced()).textSelection(.enabled)
                            Spacer()
                            if !showAdvanced, server == settings.selectedTSAURL { AdvancedBadge() }
                            Button(role: .destructive) {
                                tsaToDelete = server
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Odstrániť TSA server")
                        }
                    }
                    HStack {
                        TextField("Nový server", text: $newTSAURL, prompt: Text("https://vlastna-tsa.sk/tsp"))
                        Button("Pridať") { addTSA() }
                            .disabled(newTSAURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    AdvancedSectionHeader(title: "Vlastné TSA servery")
                }
            }
        }
        .onChange(of: settingsStore.settings.selectedTSAURL) {
            tsaTestToken = UUID()
            tsaTestStatus = nil
            tsaTestFailed = false
            isTestingTSA = false
        }
        .confirmationDialog("Naozaj chcete odstrániť tento TSA server?",
                            isPresented: Binding(get: { tsaToDelete != nil },
                                                 set: { if !$0 { tsaToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Odstrániť TSA server", role: .destructive) { deleteTSA() }
            Button("Zrušiť", role: .cancel) { tsaToDelete = nil }
        } message: {
            Text("Server bude odstránený zo zoznamu vlastných TSA služieb.")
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
                finish(failed: true, message: "Neplatná adresa TSA.")
                return
            }
            do {
                let reply = try await RFC3161TimestampClient()
                    .requestToken(for: Data("chevron7-tsa-connectivity-test".utf8), tsaURL: url)
                if let time = reply.genTime {
                    finish(failed: false,
                           message: "Pečiatka prijatá (\(AttestationClauseGenerator.isoFormatter.string(from: time)))")
                } else {
                    finish(failed: false, message: "Token prijatý (\(reply.token.count) B).")
                }
            } catch {
                finish(failed: true, message: error.localizedDescription)
            }
        }
    }
}
