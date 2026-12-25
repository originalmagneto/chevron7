// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import SwiftUI

/// "Uložiť bez podpisu do Dokumentov" in the toolbar and in the File menu, so that another device can sign the document.
struct UnsignedCopyAction: ViewModifier {
    let store: SigningSessionStore
    @AppStorage(DocumentWatcher.folderKey) private var folder = Data()
    @State private var result: UnsignedCopyResult?
    @State private var saving = false

    private var offered: Bool { store.canSaveUnsigned(to: folder) }

    func body(content: Content) -> some View {
        content
            .toolbar {
                if offered {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: save) {
                            Label("Uložiť bez podpisu do Dokumentov", systemImage: "folder.badge.plus")
                        }
                        .help("Uložiť bez podpisu do Dokumentov, napríklad na podpis na iPhone")
                        .disabled(saving)
                        .accessibilityIdentifier("documents.saveUnsigned")
                    }
                }
            }
            .focusedSceneValue(\.saveUnsigned, offered && !saving ? { save() } : nil)
            .alert(result?.title ?? "", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } }),
                   presenting: result) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0.message) }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        let folder = folder
        Task {
            defer { saving = false }
            do { result = .saved(try await store.saveUnsigned(to: folder), in: folder) }
            catch { result = .failed(error) }
        }
    }
}

/// What the person hears after "Uložiť bez podpisu do Dokumentov".
struct UnsignedCopyResult: Equatable {
    let title: String
    let message: String

    static func saved(_ name: String, in grant: Data) -> Self {
        let place = (try? PhoneOutputFolder.resolve(grant)).map(PhoneOutputFolder.displayName) ?? "Dokumenty"
        return Self(title: "Uložené v Dokumentoch",
                    message: "Nepodpísaný dokument „\(name)“ je v priečinku \(place). Otvorený dokument sa nezmenil.")
    }

    static func failed(_ error: Error) -> Self {
        let reason = (error as? DocumentLibrary.Failure)?.errorDescription ?? (error as? SigningError)?.errorDescription
        return Self(title: "Dokument sa nepodarilo uložiť do Dokumentov",
                    message: reason ?? "Skontrolujte iCloud Drive alebo priečinok a skúste to znova.")
    }
}
