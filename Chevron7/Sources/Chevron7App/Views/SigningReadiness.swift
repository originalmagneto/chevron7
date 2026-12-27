// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import SwiftUI

/// The sentence next to the sign button: what is missing, or why the last attempt failed.
enum SigningReadiness: Equatable {
    case waiting(String)
    case failed(String)

    @MainActor
    init?(store: SigningSessionStore, missingDriver: MissingDriverAdvice?) {
        if store.isSigning { return nil }
        if let error = store.lastError, !error.isEmpty { self = .failed(error); return }
        if store.unconfirmedDocumentID != nil { return nil }
        if store.isResolvingCertificate { self = .waiting("Načítavam certifikát z karty…"); return }
        if store.externalSigningIsBusy() { self = .waiting("Chevron7 práve spracúva inú požiadavku na podpis."); return }
        guard !store.canSign else { return nil }
        if store.identities.isEmpty {
            guard let missingDriver else {
                self = .waiting("Vložte občiansky preukaz alebo kartu do čítačky."); return
            }
            self = .waiting(missingDriver.drivers.count == 1
                ? "Karte v čítačke chýba ovládač \(missingDriver.drivers[0].name)."
                : "Karte v čítačke chýba ovládač.")
        } else if store.selectedIdentityID == nil {
            self = .waiting(store.certificateLoadError ?? "Vyberte certifikát v nastaveniach podpisu.")
        } else {
            return nil
        }
    }

    var text: String {
        switch self { case .waiting(let text), .failed(let text): text }
    }

    var isFailure: Bool { if case .failed = self { true } else { false } }
}

/// Colour only in the symbol: green or orange words on a light window are hard to read.
struct StatusLabel: View {
    let text: String
    let systemImage: String
    let tint: Color

    init(_ text: String, systemImage: String, tint: Color) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        Label { Text(text).foregroundStyle(.primary) } icon: { Image(systemName: systemImage).foregroundStyle(tint) }
    }
}

struct SigningReadinessLabel: View {
    let readiness: SigningReadiness
    @State private var showsAll = false

    /// Longer than two lines next to the button.
    private var isLong: Bool { readiness.text.count > 90 || readiness.text.contains("\n") }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusLabel(readiness.text, systemImage: readiness.isFailure ? "xmark.octagon.fill" : "exclamationmark.circle.fill",
                        tint: readiness.isFailure ? .red : .orange)
                .font(.callout)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .help(readiness.text)
            if isLong {
                Button("Celá správa") { showsAll = true }
                    .buttonStyle(.link)
                    .fixedSize()
                    .popover(isPresented: $showsAll) {
                        ScrollView {
                            Text(readiness.text).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        }
                        .frame(width: 380)
                        .frame(maxHeight: 320)
                    }
            }
        }
    }
}
