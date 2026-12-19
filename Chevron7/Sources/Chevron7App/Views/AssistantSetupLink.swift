// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

/// One optional route to the instructions from the welcome page and the empty workspace.
struct AssistantSetupLink: View {
    var reminder = false
    private var reason: String {
        let inventory = AssistantInventory.shared
        if inventory.attention.count == 1, let client = inventory.attention.first,
           let status = inventory.states[client] { return status.reminder }
        return "Pozrite si stav pluginov a skillov v nastaveniach."
    }
    private var clients: String {
        AssistantInventory.shared.attention.map(\.rawValue).joined(separator: ", ")
    }

    var body: some View {
        OpenSettingsButton(pane: .assistants) {
            HStack(spacing: 12) {
                ChevronSymbolTile(symbol: SettingsPane.assistants.symbol, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(reminder && !clients.isEmpty ? "Chevron7 pre " + clients : "Pluginy pre Codex a Claude Code")
                        .font(.body.weight(.semibold))
                    Text(reminder && !clients.isEmpty ? reason : "Overujte podpisy cez asistenta. Pozrite si návod na inštaláciu aj pre ďalších klientov MCP.")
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
