// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import CryptoKit
import SwiftUI

enum EidentitaKey {
    /// A key in the Keychain that decodes; the display is derived from it, never regenerated.
    static func isStored() -> Bool {
        guard let raw = try? AGPKeyStore().loadPrivateKey() else { return false }
        return (try? P256.Signing.PrivateKey(rawRepresentation: raw)) != nil
    }
}

/// The portal-side eIdentita setup, kept out of the pane so the pane shows only status.
struct EidentitaSetupSheet: View {
    @Bindable var settingsStore: AppSettingsStore
    @Environment(\.settingsReadDeviceStatus) private var readDeviceStatus
    let onClose: () -> Void
    @State private var keyStored = false
    @State private var publicPEM = ""
    @State private var error: String?
    @State private var busy = false
    @State private var verified = false
    @State private var showDeleteKey = false

    /// The portal-side setup, as the Autogram Portal's organization settings show it
    /// since its tenants (2026-09-30).
    static let steps = [
        "Prihláste sa na portál Autogram z poľa Portál a otvorte Nastavenia. Predvolený je testovací portál, kde Slovensko.Digital dnes sprístupňuje API; ostrý portál je agp.slovensko.digital.",
        "Ak pod poľom „Verejný kľúč API tokenu“ stojí, že API prístup nie je zapnutý, požiadajte Slovensko.Digital o jeho zapnutie pre vašu organizáciu. Kľúč vkladá vlastník organizácie.",
        "Tu kliknite na „Vygenerovať kľúč“, skopírujte verejný kľúč, vložte ho na portáli do poľa „Verejný kľúč API tokenu“ a kliknite na Uložiť.",
        "Do poľa ID organizácie prepíšte číslo z vety pod tým poľom na portáli: „V tokene použite sub = …“.",
        "Kliknite na „Overiť“. Pri podpise potom vyberte Podpísať mobilom a eIdentitu.",
    ]

    var body: some View {
        SettingsGuide(title: "Nastaviť eIdentitu",
                      subtitle: "QR kód z portálu Autogram naskenujete v aplikácii eIDENTITA.",
                      symbol: "person.badge.key.fill", steps: Self.steps, onClose: onClose) {
            Section {
                TextField("Portál", text: $settingsStore.settings.agpBaseURL,
                          prompt: Text(AGPClient.defaultBaseURL.absoluteString))
                TextField("ID organizácie", text: $settingsStore.settings.agpUserID,
                          prompt: Text("číslo „sub“ z Nastavení na portáli"))
            } header: {
                Label("Portál", systemImage: "globe")
                    .labelStyle(ChevronSectionLabelStyle())
            }
            Section {
                HStack {
                    Button(keyStored ? "Vygenerovať nový kľúč" : "Vygenerovať kľúč") { generateKey() }
                    Button("Overiť") { verify() }
                        .disabled(!keyStored)
                    Spacer()
                    if keyStored {
                        Button("Odstrániť kľúč…", role: .destructive) { showDeleteKey = true }
                    }
                    if busy { ProgressView().controlSize(.small) }
                    if verified {
                        Label("Overené", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    }
                }
                .disabled(busy)
                if !publicPEM.isEmpty {
                    Text(publicPEM)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(publicPEM, forType: .string)
                    } label: {
                        Label("Skopírovať verejný kľúč", systemImage: "doc.on.doc")
                    }
                }
                if let error { InlineError(message: error) }
            } header: {
                Label("Kľúč", systemImage: "key")
                    .labelStyle(ChevronSectionLabelStyle())
            } footer: {
                Text("Súkromný kľúč zostáva v Kľúčenke tohto Macu. Pre každú požiadavku sa vytvorí nový token s platnosťou niekoľko minút.")
            }
        }
        .frame(width: 560, height: 620)
        .onAppear { if readDeviceStatus { loadKey() } }
        .confirmationDialog("Odstrániť kľúč eIdentity?", isPresented: $showDeleteKey, titleVisibility: .visible) {
            Button("Odstrániť kľúč", role: .destructive) { deleteKey() }
            Button("Zrušiť", role: .cancel) {}
        } message: {
            Text("Podpis cez eIdentitu prestane fungovať, kým nevygenerujete nový kľúč a nevložíte ho na portáli.")
        }
    }

    private func loadKey() {
        if let raw = try? AGPKeyStore().loadPrivateKey(),
           let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            keyStored = true
            publicPEM = AGPTokenMinter.spkiPEM(publicKey: key.publicKey)
        } else {
            keyStored = false
            publicPEM = ""
        }
    }

    private func deleteKey() {
        error = nil
        verified = false
        do { try AGPKeyStore().delete() } catch { self.error = error.localizedDescription }
        loadKey()
    }

    private func generateKey() {
        busy = true
        error = nil
        verified = false
        Task {
            do {
                let key = AGPTokenMinter.generateKey()
                try AGPKeyStore().savePrivateKey(Data(key.rawRepresentation))
                publicPEM = AGPTokenMinter.spkiPEM(publicKey: key.publicKey)
                keyStored = true
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    private func verify() {
        busy = true
        error = nil
        verified = false
        Task {
            do {
                let client = try AGPClient.configured(
                    userID: settingsStore.settings.agpUserID,
                    baseURL: settingsStore.settings.agpBaseURLValue,
                    keyStore: AGPKeyStore())
                guard try await client.verifyToken() else { throw AGPError.invalidResponse }
                verified = true
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
