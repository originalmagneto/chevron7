// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import SwiftUI

struct MobileSettingsPane: View {
    @Bindable var settingsStore: AppSettingsStore
    @Environment(\.settingsReadDeviceStatus) private var readDeviceStatus
    @State private var keyStored = false
    @State private var showSetup = false

    var body: some View {
        let settings = settingsStore.settings
        let pills = SettingsStatus.mobile(mobileSigningEnabled: settings.mobileSigningEnabled,
                                          eidentitaKeyStored: keyStored, eidentitaUserID: settings.agpUserID)
        SettingsPaneForm(pane: .mobile, pills: pills) {
            SettingsGroup(section: .phone) {
                Toggle(isOn: $settingsStore.settings.mobileSigningEnabled) {
                    Text("Ponúkať podpis mobilom")
                    Text(NearbyVerification.isAvailable
                         ? "Občianskym preukazom s NFC cez Chevron7 na iPhone, Autogram v mobile alebo eIdentitu"
                         : "Občianskym preukazom s NFC cez Autogram v mobile alebo eIdentitu")
                }
            }

            if NearbyVerification.isAvailable {
                NearbyPhoneSection(readsKeychain: readDeviceStatus)
            }

            DocumentFolderSettings()

            SettingsGroup(section: .phoneApps) {
                LabeledContent {
                    Text(settings.mobileSigningEnabled ? "Pripravené" : "Vypnuté").foregroundStyle(.secondary)
                } label: {
                    Text("Autogram v mobile")
                    Text("Zašifrovaný dokument ide cez server Slovensko.Digital")
                }
                LabeledContent {
                    Button("Nastaviť eIdentitu…") { showSetup = true }
                } label: {
                    Text("eIdentita (štátna aplikácia)")
                    Text("\(SettingsStatus.eidentita(keyStored: keyStored, userID: settings.agpUserID)), \(SettingsStatus.eidentitaPortal(settings))")
                }
            } footer: {
                Text("Autogram v mobile: dokument sa zašifruje kľúčom, ktorý pozná len tento Mac, a podpíšete ho po naskenovaní QR kódu. Server dokument zmaže do 24 hodín. eIdentita: dokument sa nahrá do vášho balíka na portáli Autogram, QR kód naskenujete aplikáciou eIDENTITA a podpísaný dokument sa stiahne späť.")
            }

            SettingsDetails(pane: .mobile, isChanged: SettingsAdvancedState.avmServerIsActive(settings)) {
                SettingsGroup(section: .avmServer) {
                    TextField("Adresa", text: $settingsStore.settings.avmBaseURL,
                              prompt: Text(AVMClient.publicBaseURL.absoluteString))
                } footer: {
                    Text("Aplikácia Autogram v mobile otvára len odkazy z autogram.slovensko.digital. Iný server je určený len na testovanie.")
                }
            }
        }
        .onAppear { if readDeviceStatus { keyStored = EidentitaKey.isStored() } }
        .sheet(isPresented: $showSetup, onDismiss: {
            if readDeviceStatus { keyStored = EidentitaKey.isStored() }
        }) {
            EidentitaSetupSheet(settingsStore: settingsStore) { showSetup = false }
        }
    }
}

/// The iPhone paired for a direct transfer. Pairing itself starts by sending a PDF.
struct NearbyPhoneSection: View {
    let readsKeychain: Bool
    @State private var session: NearbySession
    @State private var showForget = false
    @State private var connecting = false
    @State private var issue: String?

    init(readsKeychain: Bool, session: NearbySession? = nil) {
        self.readsKeychain = readsKeychain
        _session = State(initialValue: session ?? NearbySession())
    }

    var body: some View {
        SettingsGroup(section: .nearbyPhone) {
            LabeledContent {
                if session.paired {
                    HStack {
                        StatusPill(model: StatusPillModel(tone: .ok, text: "Spárovaný"))
                        Button("Zabudnúť iPhone…", role: .destructive) { showForget = true }
                    }
                } else {
                    Button("Prepojiť iPhone…") { connecting = true }
                }
            } label: {
                Text("Môj iPhone")
                Text(session.paired
                     ? "Pri podpise stačí mať Chevron7 na iPhone otvorený."
                     : "Prepojíte ho raz. Na oboch zariadeniach porovnáte rovnaké číslice.")
            }
            if let issue { InlineError(message: issue) }
        } footer: {
            Text("Odporúčaný spôsob, ak máte Mac aj iPhone. Dokument prejde priamo cez lokálnu sieť, bez QR kódu a bez nahratia na server. Podpíšete tak PDF a pridáte podpis aj do podpísaného PDF alebo súboru .asice. Na ostatné dokumenty použite kartu alebo aplikácie nižšie. Časovú pečiatku pridá iPhone. Vydá ju Sectigo, k PDF pri staršej verzii aplikácie BOSA. Služba dostane iba odtlačok podpisu a uvidí IP adresu iPhonu. Zoznam zrušených certifikátov si od nej stiahne aj Mac.")
        }
        .onAppear(perform: inspect)
        // Back from a transfer in the main window, which may have paired or forgotten it.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in inspect() }
        .sheet(isPresented: $connecting, onDismiss: inspect) { DeviceConnectionSheet() }
        .confirmationDialog("Zabudnúť spárovaný iPhone?", isPresented: $showForget, titleVisibility: .visible) {
            Button("Zabudnúť iPhone", role: .destructive) {
                do { try session.forget(); issue = nil }
                catch { issue = "Párovanie sa nepodarilo odstrániť." }
            }
            Button("Zrušiť", role: .cancel) {}
        } message: {
            Text("Na iPhone tiež vyberte Prijať z Macu a Zabudnúť Mac.")
        }
    }

    private func inspect() {
        guard readsKeychain else { return }
        do { try session.inspectPair(); issue = nil }
        catch { issue = "Párovanie sa nedá načítať. Skontrolujte Kľúčenku." }
    }
}
