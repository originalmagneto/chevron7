// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import SwiftUI

/// Keep an explicit installation running if the user visits another pane.
@MainActor @Observable
final class PluginInstallation {
    static let shared = PluginInstallation()
    var running: AssistantClient?
    var justInstalled: AssistantClient?
    var errors = [AssistantClient: String]()

    var updating = false

    func start(_ client: AssistantClient, updatingTo target: String? = nil) {
        guard running == nil, client != .other else { return }
        running = client
        updating = target != nil
        justInstalled = nil
        errors[client] = nil
        Task {
            defer {
                running = nil
                updating = false
            }
            do {
                try await Task.detached {
                    if let target {
                        try AssistantPluginInstaller.updateLocally(client, target: target)
                    } else {
                        try AssistantPluginInstaller.installLocally(client)
                    }
                }.value
                justInstalled = client
            } catch AssistantPluginInstaller.Failure.otherCatalog {
                errors[client] = "Katalóg Chevron7 už má iný zdroj. Skontrolujte ho v správe pluginov asistenta. Zdroj sme nezmenili."
            } catch {
                errors[client] = updating
                    ? "Aktualizáciu sa nepodarilo overiť. Skontrolujte plugin v aplikácii \(client.rawValue)."
                    : "Inštaláciu sa nepodarilo potvrdiť. Najprv skontrolujte pluginy v aplikácii \(client.rawValue). Ak Chevron7 chýba, použite ručný postup."
            }
            await AssistantInventory.shared.refresh()
        }
    }
}

struct AssistantSettingsPane: View {
    @Environment(\.settingsReadDeviceStatus) private var live
    @State private var client: AssistantClient
    private let preview: AssistantStatus
    @State private var confirm = false
    @State private var showCommands = false
    @State private var copied: String?
    private let inventory = AssistantInventory.shared
    private let installation = PluginInstallation.shared

    init(client: AssistantClient = .codex, previewDirect: Bool = false, previewStatus: AssistantStatus? = nil) {
        _client = State(initialValue: client)
        preview = previewStatus ?? AssistantStatus(state: .missing, direct: previewDirect)
    }

    var body: some View {
        SettingsPaneForm(pane: .assistants, pills: []) {
            Section {
                Picker("Asistent", selection: $client) {
                    ForEach(AssistantClient.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(installation.running != nil)
                if client == .other {
                    manualMCP
                } else {
                    plugin
                }
            } header: {
                Label("Pripojiť asistenta", systemImage: "link")
                    .labelStyle(ChevronSectionLabelStyle())
            }
            Section {
                HStack(spacing: 12) {
                    Text(AssistantClient.sample)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    copyButton(AssistantClient.sample, label: "Kopírovať príklad")
                }
            } header: {
                Label("Vyskúšajte v novom chate bez karty", systemImage: "bubble.left")
                    .labelStyle(ChevronSectionLabelStyle())
            } footer: {
                Text("Vyberte skúšobné PDF v okne Macu. BOK ani PIN nikdy nepíšte do chatu.")
            }
            Section {
                Text("Nástroje Chevron7 používajú spoločný priečinok ~/Chevron7-MCP. Kópie a výsledky tam zostanú, kým ich neodstránite.")
                Text("Poskytovateľ AI môže dostať cesty k súborom, mená podpisujúcich a výsledky kontroly. Ostatné nástroje asistenta môžu mať vlastné oprávnenia.")
                HStack {
                    Link("Návod na webe", destination: AssistantClient.manual)
                    Spacer()
                    Link("Zdroj pluginu na GitHube", destination: AssistantClient.source)
                }
            } header: {
                Label("Prístup k dokumentom", systemImage: "lock.shield")
                    .labelStyle(ChevronSectionLabelStyle())
            }
        }
        .task {
            guard live else { return }
            await inventory.refresh()
            if let first = inventory.attention.first { client = first }
            else if inventory.states[.codex]?.detected != true && inventory.states[.claude]?.detected == true {
                client = .claude
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if live { Task { await inventory.refresh() } }
        }
        .onChange(of: client) { _, _ in
            showCommands = false
            copied = nil
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = nil }
        }
        .alert("Nainštalovať plugin pre \(client.rawValue)?", isPresented: $confirm) {
            Button("Zrušiť", role: .cancel) {}
            Button("Nainštalovať") { if live { installation.start(client) } }
        } message: {
            Text("Do predvoleného profilu aplikácie \(client.rawValue) pridáte lokálny katalóg aj plugin z Chevron7. Asistent cezň získa prístup k priečinku ~/Chevron7-MCP. Ak už používate ručné pripojenie, najprv ho vypnite. Každý podpis potvrdíte v Chevron7.")
        }
    }

    @ViewBuilder private var plugin: some View {
        let status = live ? inventory.states[client] : preview
        if installation.running == client {
            HStack {
                ProgressView().controlSize(.small)
                Text(installation.updating ? "Aktualizujem plugin…" : "Inštalujem plugin pre \(client.rawValue)…")
            }
        } else if let status {
            if status.state != .missing {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Plugin Chevron7" + (status.version.map { " " + $0 } ?? ""),
                              systemImage: status.outdated ? "arrow.triangle.2.circlepath" : status.complete ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(status.outdated ? Color.orange : status.complete ? Color.green : Color.primary)
                        Text(status.description).foregroundStyle(.secondary)
                        if status.complete && installation.justInstalled == client {
                            Text("Znova otvorte asistenta a začnite nový chat.")
                        }
                    }
                    Spacer()
                    if status.canUpdate, let target = status.updateVersion {
                        PluginUpdateButton(client: client, target: target)
                    }
                    Button { Task { await inventory.refresh() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }.help("Znova skontrolovať").accessibilityLabel("Znova skontrolovať")
                }
                if status.state == .installed && !status.canUpdate && (!status.complete || status.outdated) {
                    Text("V správe pluginov asistenta skontrolujte aktualizáciu Chevron7. Potom asistenta znova otvorte.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if !status.complete || status.outdated, let error = installation.errors[client] {
                Label(error, systemImage: "exclamationmark.triangle")
            }
            if status.state == .missing && status.direct {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Plugin Chevron7").fontWeight(.semibold)
                        Text("Z balíka aplikácie do predvoleného profilu.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Nainštalovať…") { confirm = true }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("Nainštalovať plugin pre \(client.rawValue)")
                }
                DisclosureGroup("Ručná inštalácia cez Terminál", isExpanded: $showCommands) {
                    terminal
                }
            } else if status.state == .missing {
                terminal
            }
        } else {
            ProgressView("Kontrolujem plugin, MCP a skilly…").controlSize(.small)
        }
    }

    private var terminal: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Chevron7 nechajte v priečinku Aplikácie. S nástrojom \(client == .codex ? "codex" : "claude") spustite oba príkazy v Termináli. Pridajú katalóg z GitHubu a plugin. Potom otvorte nový chat.")
            code
            copyButton(client.instructions, label: "Kopírovať príkazy")
        }
        .padding(.vertical, 4)
    }

    private var manualMCP: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Vyberte lokálny server MCP cez stdio. Ak váš klient používa mcpServers, pridajte doň položku chevron7. Existujúce servery zachovajte a klienta znova otvorte.")
            code
            copyButton(client.instructions, label: "Kopírovať JSON")
        }
    }

    private var code: some View {
        Text(verbatim: client.instructions)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }

    private func copyButton(_ text: String, label: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(text, forType: .string) { copied = text }
        } label: {
            Label(copied == text ? "Skopírované" : label,
                  systemImage: copied == text ? "checkmark" : "doc.on.doc")
        }
    }
}
