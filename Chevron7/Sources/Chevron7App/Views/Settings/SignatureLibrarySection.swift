// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import SwiftUI
import UniformTypeIdentifiers

/// The graphic signatures the person can place on a PDF: see, add, name and remove them without
/// an open document. The exchange with the phone appears only where it is available.
struct SignatureLibrarySection: View {
    /// Nil in offline previews and tests, which must not read this Mac's library.
    let store: SignatureAssetStore?
    /// Snapshots show a state of the exchange without a folder or the app's preferences.
    var syncPreview: InkSyncState?
    @AppStorage("phoneOutput.folder") private var bookmark = Data()
    @AppStorage("phoneOutput.inkConsent") private var consent = ""
    @State private var progress = MacInkProgress.shared
    @State private var assets: [SignatureAsset] = []
    @State private var titles: [UUID: String] = [:]
    @State private var renaming: UUID?
    @State private var hasRemoved = false
    @State private var importing = false
    @State private var removal: SignatureAsset?
    @State private var message: String?

    private var sync: InkSyncState? {
        if let syncPreview { return syncPreview }
        guard store != nil, PhoneSync.isAvailable else { return nil }
        let selection = PhoneFolderSelection(bookmark: bookmark, consent: consent)
        return InkSyncState(folder: InkSyncState.folder(for: bookmark), isOn: selection.syncsInk,
                            isRunning: progress.running, outcome: progress.outcome(for: selection))
    }

    var body: some View {
        let sync = sync
        SettingsGroup(section: .signatures) {
            if assets.isEmpty {
                Label("Zatiaľ nemáte uložený grafický podpis.", systemImage: "signature")
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    ForEach(assets) { tile($0, name: titles[$0.id] ?? "") }
                }
                .padding(.vertical, 4)
            }
            if let message {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            buttons(syncsWithPhone: sync?.isOn == true)
            if let sync {
                SignatureSyncRow(state: sync, turn: turnSync) { progress.requestID = UUID() }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Obrázok podpisu vyberiete pri podpisovaní PDF a umiestnite ho na stranu. Pridajte PNG, JPEG alebo prvú stranu PDF, najlepšie s priehľadným pozadím. Samotný obrázok nenahrádza elektronický podpis.")
                if sync != nil {
                    Text("Synchronizáciu zapnite najprv na iPhone v časti Vizuálny podpis, potom tu.")
                }
            }
        }
    }

    /// Always present, so the panels, the alert and the reload belong to one row of the form.
    private func buttons(syncsWithPhone: Bool) -> some View {
        HStack {
            Button("Pridať podpis…", systemImage: "plus") { importing = true }
                .accessibilityIdentifier("settings.signature.add")
            Spacer()
            if hasRemoved, let store {
                Button("Odstránené vo Finderi") { NSWorkspace.shared.open(store.removedDirectory) }
                    .buttonStyle(.link)
            }
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: SignatureAssetStore.libraryChanged)) { _ in reload() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png, .jpeg, .pdf]) { result in
            if case .success(let url) = result { add(url) }
        }
        .fileDialogMessage("Vyberte obrázok alebo PDF so samotným podpisom. Z PDF sa použije prvá strana.")
        .alert(SignatureRemoval.title, isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { asset in
            Button("Zrušiť", role: .cancel) {}
            Button("Odstrániť", role: .destructive) { remove(asset) }
        } message: { _ in
            Text(SignatureRemoval.message(syncsWithPhone: syncsWithPhone))
        }
    }

    private func tile(_ asset: SignatureAsset, name: String) -> some View {
        VStack(spacing: 6) {
            Group {
                if let store, let image = NSImage(contentsOf: store.fileURL(for: asset)) {
                    Image(nsImage: image).resizable().scaledToFit().padding(8)
                } else {
                    Image(systemName: "photo").foregroundStyle(.gray)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            // Paper, in both appearances: the ink is dark and ends on a white page.
            .background(.white, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)))
            .privacySensitive()
            .accessibilityHidden(true)
            if renaming == asset.id, let store {
                SignatureNameField(asset: asset, name: name, store: store) { saved in
                    // The pencil of another signature may have taken over already.
                    if renaming == asset.id { renaming = nil }
                    if saved { changed() } else { message = "Názov sa nepodarilo uložiť." }
                }
            } else {
                HStack(spacing: 8) {
                    Text(name).font(.caption).lineLimit(1).truncationMode(.tail).help(name)
                    Spacer(minLength: 0)
                    Button("Premenovať \(name)", systemImage: "pencil") { renaming = asset.id }
                        .help("Premenovať")
                    Button("Odstrániť \(name)", systemImage: "trash", role: .destructive) { removal = asset }
                        .help("Odstrániť grafický podpis")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(minHeight: 22)
            }
        }
    }

    private func turnSync(_ on: Bool) {
        // A preview has nothing to turn on.
        guard syncPreview == nil else { return }
        guard on else { consent = ""; return }
        let folder = bookmark
        Task {
            do {
                let approved = try await progress.consent(to: folder)
                guard folder == bookmark else { return }
                message = nil
                consent = approved
            } catch { message = "Synchronizáciu sa nepodarilo zapnúť. Obrázky na tomto Macu zostali uložené." }
        }
    }

    private func reload() {
        guard let store else { return }
        do {
            assets = try store.listAssets()
            titles = store.titles(for: assets)
            hasRemoved = FileManager.default.fileExists(atPath: store.removedDirectory.path)
        } catch { message = "Grafické podpisy sa nepodarilo načítať." }
    }

    private func add(_ url: URL) {
        guard let store else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if url.pathExtension.lowercased() == "pdf" { _ = try store.importPDF(url, pageIndex: 0) }
            else { _ = try store.importImage(url) }
            changed()
        } catch { message = "Obrázok sa nepodarilo pridať. Skontrolujte, či je čitateľný a obsahuje viditeľný podpis." }
    }

    private func remove(_ asset: SignatureAsset) {
        guard let store else { return }
        guard !SignaturePlacementState.activeArtwork.contains(asset.id) else {
            message = "Tento podpis práve používate v otvorenom dokumente."
            return
        }
        do { try store.retire(asset); changed() }
        catch { message = "Podpis sa nepodarilo odstrániť." }
    }

    private func changed() {
        message = nil
        NotificationCenter.default.post(name: SignatureAssetStore.libraryChanged, object: nil)
    }
}

/// Saves while the person types: closing Settings must not lose the name. Esc returns the earlier one.
struct SignatureNameField: View {
    let asset: SignatureAsset
    let name: String
    let store: SignatureAssetStore
    /// False when the last change could not be saved.
    let done: (Bool) -> Void
    @State private var draft = ""
    @State private var before = ""
    @State private var saved = true
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Názov podpisu", text: Binding(get: { draft }, set: { draft = $0; save($0) }))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .focused($focused)
            .onAppear {
                draft = name; before = name
                // With keyboard navigation the pencil still holds the keyboard now and would keep it.
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit { finish() }
            .onExitCommand { save(before); finish() }
            .onChange(of: focused) { _, now in if !now { finish() } }
            .onDisappear { finish() }
            .accessibilityIdentifier("settings.signature.name")
    }

    private func save(_ text: String) {
        do { try store.rename(asset, to: text); saved = true } catch { saved = false }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        done(saved)
    }
}
