// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import SwiftUI
import UniformTypeIdentifiers

/// PDFs and ASiC-E containers in the folder shared with the iPhone. Opening one leads to the ordinary signing flow.
struct DocumentsView: View {
    let canOpen: Bool
    let watcher: DocumentWatcher?
    let open: (URL) -> Void
    @AppStorage("phoneOutput.folder") private var bookmark = Data()
    @Environment(\.scenePhase) private var phase
    @State private var shelf: DocumentShelf
    @State private var selected: String?
    @State private var picking = false
    @State private var renamed: DocumentLibrary.Item?
    @State private var removed: DocumentLibrary.Item?

    init(canOpen: Bool, watcher: DocumentWatcher? = nil, open: @escaping (URL) -> Void) {
        (self.canOpen, self.watcher, self.open) = (canOpen, watcher, open)
        _shelf = State(initialValue: DocumentShelf(inbox: watcher?.inbox, isVisit: { watcher?.isActive() == true }))
    }

    var body: some View {
        Group {
            if bookmark.isEmpty { invitation }
            else if shelf.unavailable { lost }
            else if let items = shelf.items { list(items) }
            else { ProgressView("Načítavam dokumenty…").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .chevronWorkspace()
        .task(id: phase == .background ? Data() : bookmark) {
            guard phase != .background else { return }
            await shelf.follow(bookmark.isEmpty ? nil : bookmark)
        }
        .onAppear { watcher?.inbox.opened() }
        .task(id: shelf.items == nil) { await announceVisit() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await shelf.refresh()
                await announceVisit()
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: ContainerFileTypes.documents, allowsMultipleSelection: true) { result in
            if case .success(let files) = result { Task { await shelf.add(files) } }
        }
        // A system alert gives the keyboard to its cancel button when keyboard navigation is on.
        .sheet(item: $renamed) { item in
            DocumentNameSheet(title: item.title) { title in Task { await shelf.rename(item, to: title) } }
        }
        .alert("Presunúť dokument do Koša?", isPresented: shown($removed), presenting: removed) { item in
            Button("Presunúť do Koša", role: .destructive) { Task { await shelf.remove(item) } }
            Button("Zrušiť", role: .cancel) {}
        } message: { item in Text("„\(item.label)“ zmizne aj z iPhonu. Kým Kôš nevysypete, dá sa obnoviť.") }
    }

    /// The question comes with the list, which explains it.
    private func announceVisit() async {
        if shelf.items != nil { await watcher?.documentsOpened() }
    }

    private func shown(_ item: Binding<DocumentLibrary.Item?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private var invitation: some View {
        ContentUnavailableView {
            Label("Dokumenty na Macu aj iPhone", systemImage: "folder")
        } description: {
            Text("PDF alebo .asice pripravíte na jednom zariadení a podpíšete na druhom. Z Macu sa uloží iba to, čo sem pridáte alebo tu podpíšete. Súbory budú vo vašom iCloude alebo v priečinku, ktorý vyberiete.")
                .frame(maxWidth: 440)
        } actions: { DocumentFolderButtons(prominent: true) }
    }

    private var lost: some View {
        ContentUnavailableView {
            Label("Priečinok nie je dostupný", systemImage: "exclamationmark.icloud")
        } description: {
            Text("Skontrolujte iCloud Drive alebo priečinok pripojte znova.")
        } actions: { DocumentFolderButtons(prominent: true) }
    }

    private func list(_ items: [DocumentLibrary.Item]) -> some View {
        let found = shelf.found
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                DocumentFolderName().font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if shelf.working { ProgressView().controlSize(.small) }
                Button("Pridať súbor…", systemImage: "plus") { picking = true }
                    .fixedSize().disabled(shelf.working).accessibilityIdentifier("documents.add")
                ContinuityCameraButton(title: "Naskenovať iPhonom…") { pdf in
                    Task { await shelf.addScan(pdf) }
                }
                .fixedSize().disabled(shelf.working).accessibilityIdentifier("documents.scan")
            }.padding(.horizontal, 20).padding(.vertical, 12)
            if watcher?.isAsking == true {
                Text("Chevron7 vás môže upozorniť, keď pribudne dokument z iného zariadenia. Povolenie platí aj pre správy o konverziách a podpisoch z Findera.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 10)
            }
            if let problem = shelf.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 10)
            }
            List(selection: $selected) {
                section("Na podpis", found.filter { $0.isSigned == false })
                section("S podpisom", found.filter { $0.isSigned == true }, note: "Platnosť podpisov tu neoverujeme.")
                section("Ostatné", found.filter { $0.isSigned == nil })
            }
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self) { names in
                if let item = item(names) { actions(item) }
            } primaryAction: { names in
                if let item = item(names) { choose(item) }
            }
            .onDeleteCommand { removed = item(Set([selected].compactMap { $0 })) }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("Zatiaľ žiadne dokumenty", systemImage: "doc",
                        description: Text("Pridajte PDF alebo .asice. Objavia sa tu aj dokumenty a skeny, ktoré pridáte na iPhone."))
                } else if found.isEmpty { ContentUnavailableView.search(text: shelf.search) }
            }
        }
        .searchable(text: $shelf.search, prompt: "Hľadať podľa názvu")
        .toolbar {
            SendToolbarItem(files: Self.filesToSend(found, selected: selected))
        }
    }

    /// Only a visible row: a search may hide the selected document.
    static func filesToSend(_ visible: [DocumentLibrary.Item], selected: String?) -> [URL] {
        visible.filter { $0.name == selected && $0.isLocal }.map(\.url)
    }

    @ViewBuilder private func section(_ name: String, _ items: [DocumentLibrary.Item], note: String? = nil) -> some View {
        if !items.isEmpty {
            Section {
                // On the row itself, so the list starts the drag. Inside the row its selection tracking takes the mouse.
                ForEach(items) { row($0).fileDrag($0.isLocal ? $0.url : nil).tag($0.name) }
            } header: {
                HStack {
                    Text(name)
                    if let note { Text(note).font(.caption).fontWeight(.regular).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func row(_ item: DocumentLibrary.Item) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: item.isLocal ? item.isSigned == true ? "signature" : "doc.text" : "icloud.and.arrow.down")
                    .foregroundStyle(.secondary).frame(width: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 4) {
                        if watcher?.inbox.isNew(item) == true {
                            Text("Nový").fontWeight(.semibold).foregroundStyle(.primary)
                            Text("·").accessibilityHidden(true)
                        }
                        Text(detail(item))
                    }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.privacySensitive()
            }
            Spacer(minLength: 8)
            Button(openLabel(item)) { choose(item) }
                .controlSize(.small).disabled(!canOpen || shelf.working)
            Menu { actions(item) } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Ďalšie možnosti pre \(item.label)")
        }.padding(.vertical, 4)
    }

    @ViewBuilder private func actions(_ item: DocumentLibrary.Item) -> some View {
        Button(openLabel(item), systemImage: item.isLocal ? "signature" : "icloud.and.arrow.down") { choose(item) }.disabled(!canOpen)
        if item.isLocal { ShareLink("Poslať…", item: item.url) }
        Button("Zobraziť vo Finderi", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Divider()
        Button("Premenovať…", systemImage: "pencil") { renamed = item }
        Button("Presunúť do Koša…", systemImage: "trash", role: .destructive) { removed = item }
    }

    private func openLabel(_ item: DocumentLibrary.Item) -> String {
        item.isLocal ? item.isSigned == true ? "Pridať podpis" : "Podpísať" : "Stiahnuť"
    }

    private func detail(_ item: DocumentLibrary.Item) -> String {
        (item.isContainer ? ".\(item.kind) · " : "")
            + (item.isLocal ? item.modified.formatted(.dateTime.day().month().year().hour().minute()
                .locale(Locale(identifier: "sk_SK"))) : "Iba v iCloude")
    }

    private func item(_ names: Set<String>) -> DocumentLibrary.Item? {
        names.first.flatMap { name in shelf.items?.first { $0.name == name } }
    }

    private func choose(_ item: DocumentLibrary.Item) {
        guard item.isLocal else { Task { await shelf.download(item) }; return }
        if canOpen { open(item.url) }
    }
}

private struct DocumentNameSheet: View {
    @State var title: String
    let rename: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var naming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Premenovať dokument").font(.headline)
            TextField("Názov", text: $title).focused($naming)
            Text("Názov sa zmení aj na iPhone.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Zrušiť", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Premenovať") { rename(title); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 380)
        .defaultFocus($naming, true)
    }
}
