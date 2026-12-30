// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import SwiftUI

/// Progress of a page's PDF on the paired iPhone.
struct PortalPhoneSheet: View {
    let flow: PortalPhoneCoordinator
    let filename: String
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "laptopcomputer.and.iphone")
                .font(.system(size: 31))
                .chevronSymbol()
                .accessibilityHidden(true)
            Text("Chevron7 na iPhone").font(.title2.bold())
            Text(filename).lineLimit(2).truncationMode(.middle)
            ProgressView().controlSize(.small)
            Text(text)
            if flow.session.phase == .reviewing {
                Text("Zrušenie na Macu nezruší už vytvorený podpis.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Zrušiť", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
            }
            .controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(26)
        .frame(width: 440)
    }

    private var text: String {
        switch flow.session.phase {
        case .searching: "Hľadám váš iPhone. Otvorte na ňom Chevron7 a nechajte zobrazenú úvodnú obrazovku."
        case .connecting, .waiting: "Spájam sa s iPhonom…"
        case .reviewing: "Na iPhone skontrolujte dokument a podpíšte ho občianskym preukazom. Chevron7 nechajte otvorený."
        case .verifying, .delivering, .saved: "Kontrolujem podpis z iPhonu…"
        default: "Pripravujem dokument…"
        }
    }
}
