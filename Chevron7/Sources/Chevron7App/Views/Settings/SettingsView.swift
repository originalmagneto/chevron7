// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

/// A direct link takes priority for one opening, including when a duplicate
/// app would otherwise send an ordinary Settings launch to Safari, Chrome a Finder.
@MainActor @Observable
final class SettingsRoute {
    static let shared = SettingsRoute()
    var requested: SettingsTarget?

    func takeRequest() -> SettingsTarget? {
        defer { requested = nil }
        return requested
    }
}

/// Settings as System Settings lays them out: places in a sidebar with search above them,
/// technical rows of each place under its "Podrobnosti".
struct SettingsView: View {
    @Bindable var settingsStore: AppSettingsStore
    var waitForLearningWrites: @MainActor () async -> Void = {}
    @AppStorage("settings.selectedPane") private var storedPane = ""
    @AppStorage(Onboarding.assistantTipKey) private var showAssistantTip = false
    @State private var selection: SettingsPane?
    @State private var focus: SettingsFocus?
    @State private var query = ""
    @State private var result: SettingsSection?

    private var results: [SettingsSection] {
        SettingsSection.search(query, in: SettingsSection.available(
            otherCopies: !DuplicateAppCopyMonitor.shared.copies.isEmpty))
    }

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(selection: Binding(get: { selection }, set: { pane in
                // Choosing a place by hand ends the mark a link or a search left.
                focus = nil
                if let pane { selection = pane }
            }), query: $query, result: $result, results: results)
        } detail: {
            SettingsDetail(pane: selection ?? .signing, settingsStore: settingsStore,
                           waitForLearningWrites: waitForLearningWrites)
                .environment(\.settingsFocus, focus)
        }
        // Return in the sidebar search field reaches only the split view itself.
        .onSubmit(of: .search) {
            guard let first = results.first else { return }
            if result == first { open(SettingsTarget(section: first)) } else { result = first }
        }
        .onChange(of: query) { _, _ in result = nil }
        .onChange(of: result) { _, section in
            if let section { open(SettingsTarget(section: section)) }
        }
        .onAppear {
            open(SettingsRoute.shared.takeRequest() ?? SettingsTarget(pane: SettingsPane.initial(
                stored: storedPane, hasOtherAppCopies: DuplicateAppCopyMonitor.shared.hasTrashableCopy)))
        }
        .onChange(of: selection) { _, pane in
            if let pane { storedPane = pane.rawValue }
            if pane == .assistants && showAssistantTip { showAssistantTip = false }
        }
        .onChange(of: SettingsRoute.shared.requested) { _, _ in
            guard let target = SettingsRoute.shared.takeRequest() else { return }
            query = ""
            open(target)
        }
    }

    private func open(_ target: SettingsTarget) {
        selection = target.pane
        focus = target.section.map(SettingsFocus.init)
    }
}

struct SettingsDetail: View {
    let pane: SettingsPane
    let settingsStore: AppSettingsStore
    var waitForLearningWrites: @MainActor () async -> Void = {}

    var body: some View {
        switch pane {
        case .signing:
            SigningSettingsPane(settingsStore: settingsStore)
        case .conversion:
            ConversionSettingsPane(settingsStore: settingsStore, waitForLearningWrites: waitForLearningWrites)
        case .mobile:
            MobileSettingsPane(settingsStore: settingsStore)
        case .browserFinder:
            BrowserFinderSettingsPane(settingsStore: settingsStore)
        case .assistants:
            AssistantSettingsPane()
        case .general:
            GeneralSettingsPane(settingsStore: settingsStore)
        }
    }
}

/// Keep the sidebar independent of preference storage and live account discovery.
struct SettingsSidebar: View {
    @Binding var selection: SettingsPane?
    @Binding var query: String
    /// The search result that is open.
    @Binding var result: SettingsSection?
    let results: [SettingsSection]

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        Group {
            if isSearching { found } else { places }
        }
        .listStyle(.sidebar)
        .searchable(text: $query, placement: .sidebar, prompt: "Hľadať v nastaveniach")
        // Outside the search field: under it the split view ignores both.
        .toolbar(removing: .sidebarToggle)
        .navigationSplitViewColumnWidth(min: 210, ideal: 235, max: 280)
    }

    private var places: some View {
        List(SettingsPane.allCases, selection: $selection) { pane in
            Label {
                Text(pane.title)
            } icon: {
                ChevronSymbolTile(symbol: pane.symbol, size: 22)
            }
            .tag(pane)
            .padding(.vertical, 2)
        }
    }

    private var found: some View {
        List(results, selection: $result) { section in
            VStack(alignment: .leading, spacing: 1) {
                Text(section.title)
                Text(section.pane.title + (section.isDetail ? ", Podrobnosti" : ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 2)
            .tag(section)
            .accessibilityElement(children: .combine)
        }
        .overlay {
            if results.isEmpty {
                ContentUnavailableView("Nič sa nenašlo", systemImage: "magnifyingglass",
                                       description: Text("Skúste iné slovo."))
            }
        }
    }
}
