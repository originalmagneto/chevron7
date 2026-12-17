// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import SwiftUI

struct BrowserFinderSettingsPane: View {
    @Bindable var settingsStore: AppSettingsStore
    let showAdvanced: Bool
    @State private var agentStatus: WebBridgeAgentService.Status = .notRegistered
    @State private var quickAction: QuickActionVisibility = .notInstalled
    @State private var finderMessage: String?
    @State private var showFinderGuide = false
    @State private var copyMonitor = DuplicateAppCopyMonitor.shared
    @State private var copyMessage: String?
    @State private var trashingCopy: AppCopy.ID?
    @State private var extensionStatus: SafariExtensionStatus = .unknown
    @State private var extensionMessage: String?
    @State private var containerHandler: String?
    @State private var containerIsDefault = false
    @State private var containerMessage: String?
    @State private var chromium: ChromiumIntegration.Summary = .noBrowser
    @State private var chromiumMessage: String?
    @State private var showChromeGuide = false

    private var resolvedFolder: String {
        let configured = settingsStore.settings.webSigningOutputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return configured.isEmpty ? settingsStore.outputDirectory.path : (configured as NSString).expandingTildeInPath
    }

    var body: some View {
        let settings = settingsStore.settings
        let folderActive = SettingsAdvancedState.webSigningFolderIsActive(settings)
        let retentionActive = SettingsAdvancedState.webSigningRetentionIsActive(settings)
        SettingsPaneForm(pane: .browserFinder,
                         pills: SettingsStatus.browserFinder(agent: agentStatus, quickAction: quickAction,
                                                             otherCopies: copyMonitor.copies.count,
                                                             safariExtension: extensionStatus,
                                                             chromium: chromium)) {
            if !copyMonitor.copies.isEmpty || copyMessage != nil {
                otherCopiesSection
            }

            Section {
                agentStatusRow
                extensionStatusRow
                Toggle("Ukladať podpísané dokumenty aj lokálne", isOn: $settingsStore.settings.webSigningSavesLocally)
            } header: {
                Label("Safari", systemImage: "safari")
            } footer: {
                Text("Podpis z prehliadača sa vracia stránke. Bez lokálnej kópie po ňom na Macu nezostane súbor, ktorý by sa dal neskôr overiť.")
            }

            chromiumSection

            Section {
                LabeledContent("Quick Action") {
                    Text(quickActionText).foregroundStyle(.secondary)
                }
                HStack {
                    // Installed but switched off in Finder: the guide is the fix, not a reinstall.
                    if quickAction == .hiddenInFinder {
                        Button("Ako aktivovať vo Findere…") { showFinderGuide = true }
                            .buttonStyle(.glassProminent)
                    } else {
                        Button("Ako aktivovať vo Findere…") { showFinderGuide = true }
                    }
                    Spacer()
                    if quickAction == .notInstalled {
                        Button("Nainštalovať Quick Action") { install() }
                            .buttonStyle(.glassProminent)
                    }
                }
                if let finderMessage {
                    Text(finderMessage).font(.callout).foregroundStyle(.secondary)
                }
                LabeledContent("Kontajnery .asice otvára") {
                    HStack {
                        Text(containerHandler ?? "žiadna aplikácia").foregroundStyle(.secondary)
                        if !containerIsDefault {
                            Button("Otvárať v Chevron7") { makeContainerDefault() }
                        }
                    }
                }
                if let containerMessage {
                    Text(containerMessage).font(.callout).foregroundStyle(.secondary)
                }
            } header: {
                Label("Finder", systemImage: "folder")
            } footer: {
                Text("Podpíše označené PDF kartou priamo z Findera, bez hlavného okna: malé okno ukáže súbory a vaše nastavenia podpisu a podpíše ich až po vašom potvrdení. Podpisy overíte cez Služby ▸ Overiť podpisy v Chevron7. Medzerník na kontajneri ukáže jeho súbory a podpisy bez overenia.")
            }

            if showAdvanced || folderActive || retentionActive {
                Section {
                    if showAdvanced || folderActive {
                        HStack {
                            TextField("Priečinok kópií", text: $settingsStore.settings.webSigningOutputPath,
                                      prompt: Text("Predvolený priečinok aplikácie"))
                            Button("Vybrať…") { chooseFolder() }
                            if !showAdvanced { AdvancedBadge() }
                        }
                        .disabled(!settings.webSigningSavesLocally)
                        LabeledContent("Aktuálne") {
                            Text(resolvedFolder).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    if showAdvanced || retentionActive {
                        HStack {
                            Picker("Presunúť kópie do Koša", selection: $settingsStore.settings.webSigningRetentionDays) {
                                Text("Nikdy").tag(0)
                                Text("Po 7 dňoch").tag(7)
                                Text("Po 30 dňoch").tag(30)
                                Text("Po 90 dňoch").tag(90)
                            }
                            if !showAdvanced { AdvancedBadge() }
                        }
                        .disabled(!settings.webSigningSavesLocally)
                    }
                    if showAdvanced {
                        Button("Obnoviť služby macOS") {
                            finderMessage = FinderQuickActionService.refreshServicesCache()
                                ? "Registrácia služieb bola odoslaná systému macOS."
                                : "Registráciu služieb sa nepodarilo obnoviť."
                            quickAction = FinderQuickActionService.currentVisibility()
                        }
                    }
                } header: {
                    AdvancedSectionHeader()
                } footer: {
                    Text("Kôš sa týka iba kópií podpisov z prehliadača. Dokumenty podpísané v aplikácii zostávajú, kde ste ich uložili.")
                }
            }
        }
        .task {
            refreshContainerHandler()
            await refreshExtensionStatus()
        }
        // Back from Safari's settings: the person may have switched the extension on.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshContainerHandler()
            chromium = ChromiumIntegration.currentSummary()
            Task { await refreshExtensionStatus() }
        }
        .onAppear {
            copyMonitor.refresh()
            agentStatus = WebBridgeAgentService.currentStatus()
            quickAction = FinderQuickActionService.currentVisibility()
            chromium = ChromiumIntegration.currentSummary()
        }
        .sheet(isPresented: $showFinderGuide) {
            FinderGuideSheet { showFinderGuide = false }
        }
        .sheet(isPresented: $showChromeGuide) {
            ChromeGuideSheet { showChromeGuide = false }
        }
    }

    /// The Chrome extension: nothing is written into a browser's folder until the
    /// person clicks Install.
    private var chromiumSection: some View {
        Section {
            if ChromiumIntegration.hasHost {
                switch chromium {
                case .installed:
                    Label(chromium.text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .needsUpdate:
                    Label(chromium.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .notInstalled, .noBrowser:
                    Label(chromium.text, systemImage: "circle.dashed").foregroundStyle(.secondary)
                }
                HStack {
                    if ChromiumIntegration.storeURL != nil {
                        Button("Pridať do Chrome") { addFromStore() }.buttonStyle(.glassProminent)
                        Button("Pridať ručne…") { showChromeGuide = true }
                    } else {
                        Button("Ako pridať rozšírenie…") { showChromeGuide = true }
                    }
                    Spacer()
                    if chromium.isInstalled {
                        Button("Odstrániť prepojenie") {
                            chromiumMessage = ChromiumIntegration.remove()
                            chromium = ChromiumIntegration.currentSummary()
                        }
                    }
                    switch chromium {
                    case .notInstalled:
                        Button("Nainštalovať prepojenie") { installChromium() }.buttonStyle(.glassProminent)
                    case .needsUpdate:
                        Button("Obnoviť prepojenie") { installChromium() }.buttonStyle(.glassProminent)
                    case .installed, .noBrowser:
                        EmptyView()
                    }
                }
            } else {
                Label("Táto zostava Chevron7 nemá hostiteľa pre Chrome.", systemImage: "hammer")
                    .foregroundStyle(.secondary)
            }
            if let chromiumMessage {
                Text(chromiumMessage).font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Label("Chrome a ďalšie prehliadače", systemImage: "globe")
        } footer: {
            Text(ChromiumIntegration.storeURL == nil
                 ? "Prepojenie je malý súbor v priečinku prehliadača, cez ktorý sa rozšírenie spojí s Chevron7. Zapíše sa až po kliknutí a hostiteľa Chevron7 spustí iba podpísaný Chrome, Edge, Brave, Arc alebo Vivaldi. Rozšírenie zatiaľ nie je v Internetovom obchode Chrome: pridáte ho raz sami v režime pre vývojárov."
                 : "Pridať do Chrome zapíše prepojenie a otvorí rozšírenie v Internetovom obchode Chrome, kde ho pridáte jedným kliknutím. Prepojenie je malý súbor v priečinku prehliadača, cez ktorý sa rozšírenie spojí s Chevron7, a hostiteľa Chevron7 spustí iba podpísaný Chrome, Edge, Brave, Arc alebo Vivaldi. Ručne pridané rozšírenie potrebuje režim pre vývojárov.")
        }
    }

    private func addFromStore() {
        chromiumMessage = ChromiumIntegration.addFromStore()
        chromium = ChromiumIntegration.currentSummary()
    }

    private func installChromium() {
        chromiumMessage = ChromiumIntegration.install()
        chromium = ChromiumIntegration.currentSummary()
    }

    /// Other copies of the app, each with its own Safari extension that a portal may
    /// pick instead of this one's.
    private var otherCopiesSection: some View {
        Section {
            ForEach(copyMonitor.copies) { copy in
                LabeledContent {
                    otherCopyAction(copy)
                } label: {
                    Text("Chevron7 \(copy.version ?? "neznáma verzia")")
                    Text(copy.url.path).textSelection(.enabled)
                }
            }
            if let copyMessage {
                Text(copyMessage).font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Label("Ďalšie kópie Chevron7", systemImage: "square.on.square")
        } footer: {
            Text("Každá kópia pridáva do Safari vlastné rozšírenie Chevron7 a portál môže použiť rozšírenie zo staršej kópie. Podpis potom zlyhá s chybou „-200: Chevron7 nie je dostupný“. Ponechajte iba kópiu, ktorá je spustená teraz (\(DuplicateAppCopies.runningDescription)).")
        }
    }

    @ViewBuilder
    private func otherCopyAction(_ copy: AppCopy) -> some View {
        if copy.isNewerThanRunning {
            Text("Novšia ako spustená. Ukončite Chevron7, otvorte túto kópiu a staršiu odstráňte tam.")
                .font(.callout).foregroundStyle(.orange).multilineTextAlignment(.trailing)
        } else if copy.isRunning {
            Text("Je spustená. Najprv ju ukončite.")
                .font(.callout).foregroundStyle(.secondary)
        } else if trashingCopy == copy.id {
            ProgressView().controlSize(.small)
        } else {
            Button("Presunúť do Koša") {
                trashingCopy = copy.id
                Task {
                    copyMessage = await copyMonitor.moveToTrash(copy)
                    trashingCopy = nil
                }
            }
        }
    }

    private var quickActionText: String {
        switch quickAction {
        case .visible: "Zobrazená v kontextovej ponuke"
        case .hiddenInFinder: "Nainštalovaná, ale vo Findere vypnutá"
        case .notInstalled: "Nenainštalovaná"
        }
    }

    private func refreshContainerHandler() {
        containerHandler = ContainerDefaultApp.currentHandlerName()
        containerIsDefault = ContainerDefaultApp.isDefault()
    }

    private func makeContainerDefault() {
        Task {
            do {
                try await ContainerDefaultApp.makeDefault()
                containerMessage = nil
            } catch where ContainerDefaultApp.isCancellation(error) {
                containerMessage = nil
            } catch {
                containerMessage = "Predvolenú aplikáciu sa nepodarilo zmeniť: \(error.localizedDescription)"
            }
            refreshContainerHandler()
        }
    }

    private func install() {
        finderMessage = FinderQuickActionService.installQuickAction()
            ? "Quick Action bola nainštalovaná do služieb Findera."
            : "Quick Action sa nepodarilo nainštalovať."
        quickAction = FinderQuickActionService.currentVisibility()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Vybrať"
        if panel.runModal() == .OK, let url = panel.url {
            settingsStore.settings.webSigningOutputPath = url.path
        }
    }

    private func refreshExtensionStatus() async {
        extensionStatus = await SafariExtensionState.current()
        if extensionStatus == .enabled { extensionMessage = nil }
    }

    /// Whether Safari runs this app's extension at all; switched off, a portal offers
    /// D.Signer instead and the agent row above still reads fine.
    @ViewBuilder
    private var extensionStatusRow: some View {
        switch extensionStatus {
        case .enabled:
            Label("Rozšírenie Chevron7 je v Safari zapnuté.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .disabled:
            Label("Rozšírenie Chevron7 je v Safari vypnuté. Portály potom namiesto Chevron7 ponúknu D.Signer. Zapnite ho v nastaveniach Safari.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            openExtensionSettingsButton
        case .unknown:
            Label("Stav rozšírenia v Safari sa nepodarilo zistiť.", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
            openExtensionSettingsButton
        }
        if let extensionMessage {
            Text(extensionMessage).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var openExtensionSettingsButton: some View {
        Button("Otvoriť nastavenia rozšírenia v Safari…") {
            Task { extensionMessage = await SafariExtensionState.openSafariSettings() }
        }
    }

    /// The launchd agent the Safari extension reaches the app through; without it
    /// a portal never gets an answer.
    @ViewBuilder
    private var agentStatusRow: some View {
        switch agentStatus {
        case .enabled:
            Label("Prepojenie so Safari je zapnuté.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .requiresApproval:
            Label("Prepojenie so Safari čaká na povolenie v Položkách pri prihlásení.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Button("Otvoriť Položky pri prihlásení…") { WebBridgeAgentService.openLoginItemsSettings() }
        case .notRegistered:
            Label("Prepojenie so Safari nie je zaregistrované.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Button("Zaregistrovať") { agentStatus = WebBridgeAgentService.registerNow() }
        case .legacyAgentOnly:
            Label("Podpisovanie zo Safari teraz ide cez staršie prepojenie z predchádzajúcej inštalácie, ktoré macOS po reštarte sám nespustí. Kliknite na Zaregistrovať.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Button("Zaregistrovať") { agentStatus = WebBridgeAgentService.registerNow() }
        case .refusedByMacOS(legacyAgentInstalled: true):
            InlineError(message: "macOS nové prepojenie so Safari nepustí, kým eviduje staré z predchádzajúcej inštalácie. Kliknite na Odstrániť staré prepojenie, reštartujte Mac a o pár minút kliknite na Zaregistrovať. Dovtedy podpisovanie zo Safari nepôjde.")
            HStack {
                Button("Odstrániť staré prepojenie") { agentStatus = WebBridgeAgentService.retireLegacyAgent() }
                Button("Zaregistrovať") { agentStatus = WebBridgeAgentService.registerNow() }
            }
        case .refusedByMacOS(legacyAgentInstalled: false):
            InlineError(message: "macOS registráciu prepojenia so Safari zatiaľ odmieta. Ak ste práve odstránili staré prepojenie, reštartujte Mac a o pár minút kliknite na Zaregistrovať. Skontrolujte tiež, či je Chevron7 (the Software s.r.o.) zapnutý v Systémové nastavenia → Všeobecné → Položky pri prihlásení a rozšírenia → Povoliť na pozadí.")
            HStack {
                Button("Otvoriť Položky pri prihlásení…") { WebBridgeAgentService.openLoginItemsSettings() }
                Button("Zaregistrovať") { agentStatus = WebBridgeAgentService.registerNow() }
            }
        case .legacyAgentRemoved:
            Label("Staré prepojenie je v Koši. Reštartujte Mac, otvorte Chevron7 a o pár minút kliknite na Zaregistrovať.",
                  systemImage: "arrow.clockwise.circle.fill")
                .foregroundStyle(.orange)
            Button("Zaregistrovať") { agentStatus = WebBridgeAgentService.registerNow() }
        case .failed(let message):
            InlineError(message: "Prepojenie so Safari sa nepodarilo zaregistrovať: \(message)")
            Button("Otvoriť Položky pri prihlásení…") { WebBridgeAgentService.openLoginItemsSettings() }
        case .translocated:
            Label("Chevron7 beží priamo z disku DMG alebo z neprenesenej kópie, odkiaľ macOS prepojenie so Safari nedovolí. Presuňte Chevron7 do priečinka Applications a spustite ho znova.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .unsignedBuild:
            Label("Vývojárska zostava bez Developer ID: prepojenie so Safari registruje scripts/install-webbridge-agent.sh.",
                  systemImage: "hammer")
                .foregroundStyle(.secondary)
        }
    }
}

struct FinderGuideSheet: View {
    let onClose: () -> Void

    private let steps = [
        "Nainštalujte Chevron7 do priečinka Applications.",
        "Kliknite na Nainštalovať Quick Action. Chevron7 ju uloží do ~/Library/Services.",
        "Vo Findere otvorte Quick Actions → Customize… a zaškrtnite \(FinderQuickActionService.menuTitle).",
        "Označte jeden alebo viac PDF súborov.",
        "Kliknite pravým tlačidlom a zvoľte Quick Actions → \(FinderQuickActionService.menuTitle).",
        "Chevron7 otvorí PDF v časti Podpisovanie. Skontrolujte ich a podpíšte; PIN alebo BOK zadáte iba počas podpisu.",
    ]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Aktivácia vo Findere") {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        Label {
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "\(index + 1).circle.fill").foregroundStyle(.teal)
                        }
                    }
                }
                Section {
                    Text("Ak položka nie je ani v Customize…, ukončite a znova spustite Chevron7, v Rozšírených kliknite na Obnoviť služby macOS a reštartujte Finder. Workflow prijíma iba PDF súbory, nie ASiC-E kontajnery. PIN sa nikdy neukladá.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Hotovo") { onClose() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
            .padding()
        }
        .frame(width: 520, height: 460)
    }
}

struct ChromeGuideSheet: View {
    let onClose: () -> Void
    @State private var copied = false
    @State private var storeMessage: String?

    private let steps = [
        "V Chevron7 kliknite na Nainštalovať prepojenie. Potrebuje ho rozšírenie z obchodu aj ručne pridané.",
        "V prehliadači otvorte adresu chrome://extensions. Funguje aj v Edge, Brave, Arc a Vivaldi.",
        "Zapnite Režim pre vývojárov.",
        "Kliknite na Ukázať vo Finderi a priečinok ChromeExtension pretiahnite na stránku rozšírení. Alebo kliknite na Načítať rozbalené, stlačte ⌘⇧G, vložte skopírovanú cestu a potvrďte Vybrať.",
        "V zozname pribudne Chevron7. Ak chcete vidieť jeho stav, pripnite ho na panel s nástrojmi.",
        "Na portáli podpisujte ako zvyčajne. Panel Chevron7 sa otvorí nad oknom prehliadača a v hlavičke uvidíte, z ktorého prehliadača požiadavka prišla.",
    ]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Pridanie rozšírenia") {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        Label {
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "\(index + 1).circle.fill").foregroundStyle(.teal)
                        }
                    }
                    if ChromiumIntegration.hasExtension {
                        HStack {
                            Button("Ukázať vo Finderi") { ChromiumIntegration.revealExtension() }
                            Button(copied ? "Cesta skopírovaná" : "Kopírovať cestu") {
                                guard let folder = ChromiumIntegration.extensionFolder else { return }
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(folder.path, forType: .string)
                                copied = true
                            }
                        }
                    } else {
                        Text("Táto zostava Chevron7 rozšírenie neobsahuje.").foregroundStyle(.secondary)
                    }
                }
                if ChromiumIntegration.storeURL != nil {
                    Section("Z obchodu") {
                        Text("Jednoduchšie je pridať Chevron7 z Internetového obchodu Chrome. Režim pre vývojárov potom netreba a rozšírenie sa aktualizuje samo.")
                            .foregroundStyle(.secondary)
                        Button("Pridať do Chrome") { storeMessage = ChromiumIntegration.addFromStore() }
                        if let storeMessage {
                            Text(storeMessage).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Čo uvidíte v prehliadači") {
                    Text("Rozšírenie funguje, len kým je Režim pre vývojárov zapnutý. Keď ho vypnete, prehliadač rozšírenie vypne. Na stránke rozšírení potom zostanú tlačidlá pre vývojárov a pri Chevron7 odkaz Skontrolovať zobrazenia. Niektoré prehliadače, napríklad Edge, môžu pri spustení upozorniť na rozšírenia v režime pre vývojárov.")
                        .foregroundStyle(.secondary)
                    Text("Rozšírenie je súčasťou aplikácie, nová verzia teda príde s aktualizáciou Chevron7. Aby ju prehliadač použil, kliknite po aktualizácii na stránke rozšírení pri Chevron7 na ikonu obnovenia (šípka v kruhu). Ak Chevron7 presuniete, kliknite na Obnoviť prepojenie a rozšírenie pridajte znova.")
                        .foregroundStyle(.secondary)
                    Text("Rozšírenie z obchodu aj ručne pridané majú rovnaké označenie a prehliadač drží len jedno. Ak ste Chevron7 pridali ručne, pred pridaním z obchodu ho na stránke rozšírení odstráňte.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Hotovo") { onClose() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
            .padding()
        }
        .frame(width: 560, height: 620)
    }
}
