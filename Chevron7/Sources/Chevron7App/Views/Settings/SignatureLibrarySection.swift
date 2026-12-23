// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import SwiftUI
import UniformTypeIdentifiers

/// The graphic signatures the person can place on a PDF: see, add and remove them without
/// an open document. Phone sync stays in its own window and only where it is available.
struct SignatureLibrarySection: View {
    /// Nil in offline previews and tests, which must not read this Mac's library.
    let store: SignatureAssetStore?
    @Environment(\.openWindow) private var openWindow
    @State private var assets: [SignatureAsset] = []
    @State private var hasRemoved = false
    @State private var importing = false
    @State private var removal: SignatureAsset?
    @State private var message: String?

    var body: some View {
        Section {
            if assets.isEmpty {
                Label("Zatiaľ nemáte uložený grafický podpis.", systemImage: "signature")
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
                        tile(asset, name: "Podpis \(index + 1)")
                    }
                }
                .padding(.vertical, 4)
            }
            if let message {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            HStack {
                Button("Pridať podpis…", systemImage: "plus") { importing = true }
                    .accessibilityIdentifier("settings.signature.add")
                if PhoneSync.isAvailable {
                    Button("Synchronizácia s iPhonom…") { openWindow(id: MacInkLibraryView.windowID) }
                }
                Spacer()
                if hasRemoved, let store {
                    Button("Odstránené vo Finderi") { NSWorkspace.shared.open(store.removedDirectory) }
                        .buttonStyle(.link)
                }
            }
        } header: {
            Label("Grafické podpisy", systemImage: "signature")
                .labelStyle(ChevronSectionLabelStyle())
        } footer: {
            Text("Obrázok podpisu vyberiete pri podpisovaní PDF a umiestnite ho na stranu. Pridajte PNG, JPEG alebo prvú stranu PDF, najlepšie s priehľadným pozadím. Samotný obrázok nenahrádza elektronický podpis.")
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: SignatureAssetStore.libraryChanged)) { _ in reload() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png, .jpeg, .pdf]) { result in
            if case .success(let url) = result { add(url) }
        }
        .fileDialogMessage("Vyberte obrázok alebo PDF so samotným podpisom. Z PDF sa použije prvá strana.")
        .alert("Odstrániť grafický podpis?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { asset in
            Button("Zrušiť", role: .cancel) {}
            Button("Odstrániť", role: .destructive) { remove(asset) }
        } message: { _ in
            Text("Obrázok sa presunie medzi odstránené, kde ho nájdete vo Finderi. Podpísané dokumenty sa nezmenia.")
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
            HStack {
                Text(name).font(.caption)
                Spacer()
                Button("Odstrániť \(name)", systemImage: "trash", role: .destructive) { removal = asset }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Odstrániť grafický podpis")
            }
        }
    }

    private func reload() {
        guard let store else { return }
        do {
            assets = try store.listAssets()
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
