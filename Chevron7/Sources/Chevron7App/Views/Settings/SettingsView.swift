// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

/// Settings as System Settings lays them out: panes in a sidebar, Basic content always,
/// Advanced content behind one toggle at the bottom of the sidebar.
struct SettingsView: View {
    @Bindable var settingsStore: AppSettingsStore
    var waitForLearningWrites: @MainActor () async -> Void = {}
    @AppStorage("settings.showAdvanced") private var showAdvanced = false
    @AppStorage("settings.selectedPane") private var storedPane = ""
    @State private var selection: SettingsPane?

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(selection: $selection, showAdvanced: $showAdvanced)
        } detail: {
            SettingsDetail(pane: selection ?? .profile, settingsStore: settingsStore,
                           showAdvanced: showAdvanced, waitForLearningWrites: waitForLearningWrites)
        }
        .toolbar(removing: .sidebarToggle)
        .onAppear {
            let controller = settingsStore.ezzkAccountController
            selection = SettingsPane.initial(
                stored: storedPane,
                ezzkConnected: EZZKConnection.isConnected(mode: controller.mode,
                                                          hasStoredCredentials: controller.hasStoredCredentials),
                hasOtherAppCopies: DuplicateAppCopyMonitor.shared.hasTrashableCopy)
        }
        .onChange(of: selection) { _, pane in
            if let pane { storedPane = pane.rawValue }
        }
        // Another window (ZaKo's "Otvoriť nastavenia EZZK") picks the pane of an open window.
        .onChange(of: storedPane) { _, raw in
            if let pane = SettingsPane(rawValue: raw), pane != selection { selection = pane }
        }
    }
}

struct SettingsDetail: View {
    let pane: SettingsPane
    let settingsStore: AppSettingsStore
    let showAdvanced: Bool
    var waitForLearningWrites: @MainActor () async -> Void = {}

    var body: some View {
        switch pane {
        case .profile:
            ProfileSettingsPane(settingsStore: settingsStore)
        case .ezzk:
            EZZKSettingsPane(settingsStore: settingsStore, showAdvanced: showAdvanced)
        case .signing:
            SigningSettingsPane(settingsStore: settingsStore, showAdvanced: showAdvanced)
        case .mobile:
            MobileSettingsPane(settingsStore: settingsStore, showAdvanced: showAdvanced)
        case .browserFinder:
            BrowserFinderSettingsPane(settingsStore: settingsStore, showAdvanced: showAdvanced)
        case .ai:
            AISettingsPane(settingsStore: settingsStore, showAdvanced: showAdvanced,
                           waitForLearningWrites: waitForLearningWrites)
        case .general:
            GeneralSettingsPane(settingsStore: settingsStore)
        }
    }
}

/// Keep the sidebar independent of preference storage and live account discovery.
struct SettingsSidebar: View {
    @Binding var selection: SettingsPane?
    @Binding var showAdvanced: Bool

    var body: some View {
        List(SettingsPane.allCases, selection: $selection) { pane in
            Label {
                Text(pane.title)
            } icon: {
                ChevronSymbolTile(symbol: pane.symbol, size: 22)
            }
            .tag(pane)
            .padding(.vertical, 2)
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 9) {
                Chevron7Mark(size: 32)
                Text("Chevron7").font(.title3.weight(.semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
        }
        .safeAreaInset(edge: .bottom) {
            Toggle("Rozšírené nastavenia", isOn: $showAdvanced)
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("Zobrazí technické nastavenia v každej sekcii.")
        }
    }
}
