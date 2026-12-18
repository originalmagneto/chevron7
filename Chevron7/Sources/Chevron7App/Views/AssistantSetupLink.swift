// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

/// One optional route to the instructions from the welcome page and the empty workspace.
struct AssistantSetupLink: View {
    var body: some View {
        OpenSettingsButton(pane: .assistants) {
            HStack(spacing: 12) {
                ChevronSymbolTile(symbol: SettingsPane.assistants.symbol, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Pluginy pre Codex a Claude Code")
                        .font(.body.weight(.semibold))
                    Text("Overujte podpisy cez asistenta. Pozrite si návod na inštaláciu aj pre ďalších klientov MCP.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.right")
                    .font(.callout.weight(.semibold))
                    .chevronSymbol()
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Otvoriť návod v Nastaveniach v časti Asistenti AI")
        .accessibilityHint("Otvorí návod v Nastaveniach. Nič sa automaticky nenainštaluje.")
    }
}
