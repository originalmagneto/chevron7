// SPDX-License-Identifier: EUPL-1.2
import AppKit
import Chevron7Kit
import SwiftUI
import UniformTypeIdentifiers

/// Keep the folder and its separate, explicit artwork consent together across awaits.
struct PhoneFolderSelection: Equatable {
    let bookmark: Data
    let consent: String
    var syncsInk: Bool { !consent.isEmpty && consent == SignatureLibrarySync.key(for: bookmark) }
    var automatic: Bool { !bookmark.isEmpty && PhoneOutputFolder.isAutomatic(bookmark) }
    static let cloudError = "iCloud Drive nie je dostupný. Skontrolujte účet Apple a iCloud Drive v Systémových nastaveniach."
}

/// "Moje podpisy" and their background sync. Hidden until iCloud is provisioned for release.
/// A stored folder choice must not bring any of it back. Dokumenty do not depend on it.
enum PhoneSync {
    static let infoKey = "Chevron7PhoneSync"
    static let isAvailable = isEnabled(Bundle.main.object(forInfoDictionaryKey: infoKey))

    static func isEnabled(_ value: Any?) -> Bool { value as? Bool == true }
}

struct DocumentFolderSettings: View {
    @AppStorage("phoneOutput.folder") private var bookmark = Data()

    var body: some View {
        Section {
            DocumentFolderName()
            DocumentFolderButtons()
        } header: {
            Label("Dokumenty na Macu a iPhone", systemImage: "iphone")
                .labelStyle(ChevronSectionLabelStyle())
        } footer: {
            Text("Najprv zapnite Dokumenty v Chevron7 na iPhone, potom tu pripojte ten istý priečinok. Na oboch zariadeniach použite rovnaký Apple účet. Odpojením sa súbory neodstránia." + (PhoneSync.isAvailable ? " Synchronizáciu grafických podpisov zapnete v okne Moje podpisy." : ""))
        }
    }
}

/// Where the documents are. Opens the folder in Finder.
struct DocumentFolderName: View {
    @AppStorage("phoneOutput.folder") private var bookmark = Data()

    var body: some View {
        if !bookmark.isEmpty {
            if let folder = try? PhoneOutputFolder.resolve(bookmark) {
                Button { NSWorkspace.shared.open(folder) } label: {
                    Label(PhoneOutputFolder.displayName(for: folder), systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle).privacySensitive()
                }.buttonStyle(.plain).help("Otvoriť priečinok vo Finderi")
            } else {
                Text("Priečinok nie je dostupný. Pripojte ho znova.").foregroundStyle(.secondary)
            }
        }
    }
}

/// The person confirms the folder in the system panel once. The app never searches for another one.
struct DocumentFolderButtons: View {
    var prominent = false
    @AppStorage("phoneOutput.folder") private var bookmark = Data()
    @AppStorage("phoneOutput.inkConsent") private var inkConsent = ""
    @State private var choosing = false
    @State private var start: URL?
    @State private var connecting = false
    @State private var message: String?
    @State private var pending: Change?
    private struct Change {
        let selection: PhoneFolderSelection
        let folder: URL
    }
    private var selection: PhoneFolderSelection { .init(bookmark: bookmark, consent: inkConsent) }

    var body: some View {
        VStack(alignment: prominent ? .center : .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: prominent ? .center : .leading) { buttons }
            }
            if let message { Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .disabled(connecting)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): request(url)
            case .failure: message = "Priečinok sa nepodarilo vybrať."
            }
        }
        .fileDialogDefaultDirectory(start)
        .fileDialogMessage(start == nil ? "Vyberte súkromný priečinok, ktorý ste pripojili na iPhone."
                           : "Toto je priečinok Chevron7 PDF z iPhonu. Potvrďte ho.")
        .fileDialogConfirmationLabel("Pripojiť")
        .alert("Zmeniť priečinok?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { change in
            Button("Zmeniť priečinok") { connect(change) }
            Button("Zrušiť", role: .cancel) {}
        } message: { _ in
            Text("Synchronizácia grafických podpisov sa vypne. V novom priečinku ju môžete zapnúť v okne Moje podpisy. Doterajšie súbory zostanú na mieste.")
        }
    }

    @ViewBuilder private var buttons: some View {
        Group {
            if prominent { cloud.buttonStyle(.borderedProminent) } else { cloud }
            Button("Vybrať iný priečinok…") { start = nil; choosing = true }
            if !bookmark.isEmpty {
                Button("Odpojiť") { inkConsent = ""; bookmark = Data(); message = nil }
            }
        }.fixedSize()
        if connecting { ProgressView().controlSize(.small) }
    }

    private var cloud: some View {
        Button("Pripojiť iCloud…", systemImage: "icloud") {
            start = PhoneOutputFolder.phoneDocuments()
            message = start == nil ? "Priečinok z iPhonu tu ešte nie je. Zapnite Dokumenty v Chevron7 na iPhone a počkajte na iCloud Drive." : nil
            choosing = start != nil
        }.accessibilityIdentifier("documents.iCloud")
    }

    private func request(_ folder: URL) {
        let change = Change(selection: selection, folder: folder)
        if selection.syncsInk { pending = change } else { connect(change) }
    }

    private func connect(_ change: Change) {
        guard !connecting, change.selection == selection else { return }
        connecting = true
        message = nil
        Task {
            defer { connecting = false }
            do {
                let token = try await Task.detached { try PhoneOutputFolder.bookmark(change.folder) }.value
                guard change.selection == selection else { return }
                if token != bookmark { inkConsent = ""; bookmark = token }
            } catch {
                guard change.selection == selection else { return }
                message = "Vyberte samostatný priečinok, ktorý s nikým nezdieľate."
            }
        }
    }
}

extension SignedConversionResult {
    /// The signed bytes written as `output`. A container also carries its PDF preview, which must never stand in for it.
    func savedBytes(as output: URL) -> Data? {
        switch output.pathExtension.lowercased() {
        case "pdf": asicData == nil ? pdfData : nil
        case "asice": asicData
        default: nil
        }
    }
}

/// Only a deliberate action in a single completed signing session can export a Mac copy.
struct DocumentCopyButton: View {
    let bytes: Data
    let output: URL
    @AppStorage("phoneOutput.folder") private var bookmark = Data()
    @State private var destination: Data?
    @State private var saving = false
    @State private var saved = false
    @State private var failed = false

    private var alreadyThere: Bool {
        guard let folder = try? PhoneOutputFolder.resolve(bookmark) else { return false }
        return folder.resolvingSymlinksInPath().path == output.deletingLastPathComponent().resolvingSymlinksInPath().path
    }

    var body: some View {
        if !bookmark.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if saved || alreadyThere {
                    Label("Podpísaný súbor je v Dokumentoch aj pre iPhone", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Uložiť do Dokumentov", systemImage: "folder.badge.plus") { destination = bookmark }
                        .disabled(saving)
                        .accessibilityIdentifier("documents.copy")
                    if failed {
                        Text("Uloženie do Dokumentov sa nepotvrdilo. Skontrolujte priečinok. Podpis neopakujte.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .confirmationDialog("Uložiť podpísaný súbor do Dokumentov?", isPresented: Binding(
                get: { destination != nil }, set: { if !$0 { destination = nil } }
            ), titleVisibility: .visible, presenting: destination) { token in
                Button("Uložiť kópiu") { copy(to: token) }
                Button("Zrušiť", role: .cancel) {}
            } message: { token in
                let place = (try? PhoneOutputFolder.resolve(token)).map(PhoneOutputFolder.displayName) ?? "Nedostupný priečinok"
                Text("Celý súbor \(output.lastPathComponent) vrátane údajov z certifikátu sa uloží do úložiska \(place).")
            }
        }
    }

    private func copy(to token: Data) {
        guard !saving, !saved, token == bookmark else { return }
        saving = true
        failed = false
        let data = bytes, name = output.lastPathComponent
        Task {
            defer { saving = false }
            do {
                try await Task.detached { try DocumentLibrary.add(data, filename: name, to: token) }.value
                saved = true
            } catch { failed = true }
        }
    }
}
