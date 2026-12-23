// SPDX-License-Identifier: EUPL-1.2
import AppKit
import Chevron7Kit
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
private final class MacInkProgress {
    static let shared = MacInkProgress()
    var running = false
    var status = ""
    var folderKey = ""

    var lookup: (token: Data, url: URL?)?
    var requestID = UUID()

    func refresh(_ selection: PhoneFolderSelection, whileCurrent: () -> Bool) async {
        let bookmark = selection.bookmark
        guard !bookmark.isEmpty, !Task.isCancelled, whileCurrent() else { return }
        do {
            try await PhoneOutputFolder.prepare(bookmark)
            guard !Task.isCancelled, whileCurrent() else { return }
            lookup = (bookmark, try PhoneOutputFolder.resolve(bookmark))
        } catch {
            guard !Task.isCancelled, whileCurrent() else { return }
            lookup = (bookmark, nil)
            return
        }
        guard selection.syncsInk, !running else { return }
        running = true
        defer { running = false }
        folderKey = selection.consent
        status = ""
        do {
            let result = try await SignatureLibrarySync.shared.synchronize(
                in: bookmark, protecting: SignaturePlacementState.activeArtwork)
            if result.changed {
                NotificationCenter.default.post(name: SignatureAssetStore.libraryChanged, object: nil)
            }
            guard !Task.isCancelled, whileCurrent() else { return }
            status = "Synchronizované grafiky (\(result.count))."
            if result.skipped > 0 { status += " Preskočené nekompatibilné grafiky (\(result.skipped))." }
            if result.deferred > 0 { status += " Odložené odstránenia (\(result.deferred))." }
        } catch {
            guard !Task.isCancelled, whileCurrent() else { return }
            status = "Synchronizáciu sa nepodarilo dokončiť. Skontrolujte priečinok a dostupnosť súborov."
        }
    }
}

/// Prime iCloud for PDF copies even when the separate artwork consent is off.
struct MacInkSyncService: ViewModifier {
    @AppStorage("phoneOutput.folder") private var bookmark = Data()
    @AppStorage("phoneOutput.inkConsent") private var consent = ""
    @Environment(\.scenePhase) private var phase
    @State private var progress = MacInkProgress.shared

    private struct Refresh: Equatable {
        let selection: PhoneFolderSelection
        let requestID: UUID
    }

    private var active: Refresh? {
        guard PhoneSync.isAvailable, phase == .active, !bookmark.isEmpty else { return nil }
        return Refresh(selection: .init(bookmark: bookmark, consent: consent), requestID: progress.requestID)
    }

    func body(content: Content) -> some View {
        content
            .task(id: active) {
                guard let request = active else { return }
                while !Task.isCancelled, active == request {
                    await progress.refresh(request.selection) { active == request }
                    guard request.selection.syncsInk || request.selection.automatic else { return }
                    try? await Task.sleep(for: .seconds(20))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: SignatureAssetStore.libraryChanged)) { _ in
                guard active?.selection.syncsInk == true, !progress.running else { return }
                progress.requestID = UUID()
            }
    }
}

struct MacInkLibraryView: View {
    nonisolated static let windowID = "graphic-signatures"
    @AppStorage("phoneOutput.folder") private var bookmark = Data()
    @AppStorage("phoneOutput.inkConsent") private var consent = ""
    @State private var progress = MacInkProgress.shared
    @State private var assets: [SignatureAsset] = []
    @State private var importing = false
    @State private var proposed: Proposal?
    @State private var connecting = false
    @State private var connectionError: String?
    @State private var removal: SignatureAsset?
    @State private var message: String?
    @State private var hasRemoved = false
    private let store = SignatureAssetStore()
    private struct Proposal {
        let selection: PhoneFolderSelection
        let useCloud: Bool
        let destination: String

        var details: String {
            let change = useCloud
                ? "Nové kópie PDF sa budú ukladať do iCloud Drive › Chevron7 PDF. Existujúce PDF zostanú na mieste. " : ""
            return change + "Existujúce aj nové podporované grafiky sa uložia do knižnice " + destination
                + ". Každý s prístupom ich môže použiť. Na iPhone zapnite rovnakú voľbu. Odstránenia sa prenesú medzi zariadeniami. Vypnutím sa kópie nevymažú."
        }
    }
    private var selection: PhoneFolderSelection { .init(bookmark: bookmark, consent: consent) }
    private var enabled: Bool { selection.syncsInk }
    private var folder: URL? { progress.lookup?.token == bookmark ? progress.lookup?.url : nil }
    private var legacy: Bool { !bookmark.isEmpty && PhoneOutputFolder.isLegacyDrive(bookmark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Grafické podpisy", systemImage: "signature").font(.title2.bold())
                Spacer()
                Button("Pridať PNG alebo PDF…", systemImage: "plus") { importing = true }
                    .disabled(progress.running).accessibilityIdentifier("mac.ink.add")
            }
            Text("Tieto obrázky môžete použiť pri podpisovaní. Samotný obrázok nenahrádza elektronický podpis.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if assets.isEmpty {
                ContentUnavailableView("Zatiaľ nemáte uložený podpis", systemImage: "signature",
                    description: Text("Pridajte PNG, prvú stranu PDF alebo pripojte knižnicu z iPhonu."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(assets) { asset in tile(asset) }
                    }.padding(2)
                }
            }
            if let message { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if hasRemoved {
                Button("Zobraziť odstránené grafiky vo Finderi", systemImage: "folder") {
                    NSWorkspace.shared.open(store.removedDirectory)
                }.buttonStyle(.link)
            }
            Divider()
            syncControls
        }
        .padding(22).frame(minWidth: 520, minHeight: 420)
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: SignatureAssetStore.libraryChanged)) { _ in reload() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png, .pdf]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if url.pathExtension.lowercased() == "pdf" { _ = try store.importPDF(url, pageIndex: 0) }
                else { _ = try store.importPNG(url) }
                changed()
            } catch { message = "Skontrolujte, či je grafika čitateľná a obsahuje viditeľný podpis." }
        }
        .fileDialogMessage("Vyberte PNG alebo PDF so samotným podpisom. Z PDF sa použije prvá strana.")
        .onChange(of: selection) { connectionError = nil }
        .alert("Synchronizovať grafické podpisy?", isPresented: Binding(
            get: { proposed != nil }, set: { if !$0 { proposed = nil } }
        ), presenting: proposed) { proposal in
            Button(proposal.useCloud ? "Použiť iCloud" : "Zapnúť synchronizáciu") { activate(proposal) }
            Button("Zrušiť", role: .cancel) {}
        } message: { proposal in
            Text(proposal.details)
        }
        .alert("Odstrániť grafický podpis?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { asset in
            Button("Zrušiť", role: .cancel) {}
            Button("Odstrániť", role: .destructive) { remove(asset) }
        } message: { _ in
            Text("Grafika zostane na Macu v odstránených podpisoch. Pri synchronizácii sa odstránenie prenesie aj na iPhone. Podpísané dokumenty sa nezmenia.")
        }
    }

    private func tile(_ asset: SignatureAsset) -> some View {
        VStack(spacing: 8) {
            Group {
                if let image = NSImage(contentsOf: store.fileURL(for: asset)) {
                    Image(nsImage: image).resizable().scaledToFit().padding(10)
                } else { Image(systemName: "photo").foregroundStyle(.gray) }
            }
            .frame(maxWidth: .infinity).frame(height: 76)
            .background(.white, in: RoundedRectangle(cornerRadius: 9))
            .privacySensitive()
            HStack {
                Text("Podpis \((assets.firstIndex(of: asset) ?? 0) + 1)").font(.caption)
                Spacer()
                Button("Odstrániť", systemImage: "trash", role: .destructive) { removal = asset }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .disabled(progress.running).help("Presunúť do odstránených podpisov")
            }
        }
        .padding(10).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private var syncControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Toggle("Synchronizovať grafické podpisy s iPhonom", isOn: Binding(
                    get: { enabled },
                    set: { value in
                        if value { propose(useCloud: bookmark.isEmpty || legacy) }
                        else { consent = "" }
                    }))
                    .toggleStyle(.switch)
                    .disabled(!enabled && (connecting || (!bookmark.isEmpty && !legacy && folder == nil)))
                    .accessibilityIdentifier("mac.ink.sync")
                Spacer()
                if progress.running || connecting { ProgressView().controlSize(.small) }
                if enabled {
                    Button("Obnoviť", systemImage: "arrow.clockwise") { progress.requestID = UUID() }
                        .disabled(progress.running || connecting).accessibilityIdentifier("mac.ink.refresh")
                }
            }
            if let folder {
                Label(libraryName(for: folder), systemImage: selection.automatic ? "icloud" : "folder")
                    .foregroundStyle(.secondary).privacySensitive().lineLimit(1).truncationMode(.middle)
                if enabled && consent == progress.folderKey && !progress.status.isEmpty {
                    Text(progress.status).foregroundStyle(.secondary).font(.callout)
                }
            } else if !bookmark.isEmpty, progress.lookup?.token == bookmark, connectionError == nil {
                Text(selection.automatic ? PhoneFolderSelection.cloudError : "Pôvodný priečinok nie je dostupný.")
                    .foregroundStyle(.secondary)
            }
            if let connectionError { Text(connectionError).foregroundStyle(.secondary) }
            if !selection.automatic || (progress.lookup?.token == bookmark && folder == nil) {
                HStack {
                    Button(cloudActionTitle, systemImage: "icloud") {
                        propose(useCloud: true)
                    }
                    .disabled(connecting || progress.running)
                    .accessibilityIdentifier("mac.ink.iCloud")
                    if folder == nil {
                        OpenSettingsButton(section: .sharedDocuments) { Text("Vybrať iný priečinok…") }
                    }
                }
            }
        }
    }

    private var cloudActionTitle: String {
        if selection.automatic { return "Znova pripojiť iCloud" }
        return bookmark.isEmpty ? "Použiť iCloud" : "Prejsť na iCloud"
    }

    private func libraryName(for folder: URL) -> String {
        selection.automatic ? "Chevron7 v iCloude" : PhoneOutputFolder.displayName(for: folder) + " › Grafické podpisy"
    }

    private func propose(useCloud: Bool) {
        let destination = useCloud ? "Chevron7 v iCloude" : folder.map { libraryName(for: $0) }
        guard let destination else { return }
        proposed = Proposal(selection: selection, useCloud: useCloud, destination: destination)
    }

    private func activate(_ proposal: Proposal) {
        guard !connecting, proposal.selection == selection else { return }
        connecting = true
        connectionError = nil
        Task {
            defer { connecting = false }
            do {
                let token: Data
                if proposal.useCloud {
                    token = try await PhoneOutputFolder.automaticBookmark()
                } else {
                    token = proposal.selection.bookmark
                    try await PhoneOutputFolder.prepare(token)
                }
                guard !Task.isCancelled, proposal.selection == selection else { return }
                let url = try PhoneOutputFolder.resolve(token)
                progress.lookup = (token, url)
                if bookmark != token { bookmark = token }
                consent = SignatureLibrarySync.key(for: token)
                progress.requestID = UUID()
            } catch {
                guard proposal.selection == selection else { return }
                connectionError = proposal.useCloud || proposal.selection.automatic
                    ? PhoneFolderSelection.cloudError : "Priečinok nie je dostupný. Skontrolujte prístup v nastaveniach."
            }
        }
    }

    private func reload() {
        do {
            assets = try store.listAssets()
            hasRemoved = FileManager.default.fileExists(atPath: store.removedDirectory.path)
        } catch { message = "Knižnicu podpisov sa nepodarilo otvoriť." }
    }

    private func changed() {
        message = nil
        NotificationCenter.default.post(name: SignatureAssetStore.libraryChanged, object: nil)
    }

    private func remove(_ asset: SignatureAsset) {
        guard !SignaturePlacementState.activeArtwork.contains(asset.id) else {
            message = "Túto grafiku práve používate v otvorenom dokumente."
            return
        }
        do { try store.retire(asset); changed() }
        catch { message = "Grafiku sa nepodarilo odstrániť." }
    }
}
