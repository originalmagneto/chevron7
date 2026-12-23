// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

struct GeneralSettingsPane: View {
    @Bindable var settingsStore: AppSettingsStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SettingsPaneForm(pane: .general, pills: []) {
            Section {
                Toggle("Pamätať naposledy otvorené dokumenty", isOn: $settingsStore.settings.retainRecentDocuments)
            } header: {
                Label("Naposledy otvorené dokumenty", systemImage: "clock.arrow.circlepath")
                    .labelStyle(ChevronSectionLabelStyle())
            } footer: {
                Text("Po reštarte môžete znova otvoriť posledných osem dokumentov. V zozname sa ukladajú iba odkazy na súbory.")
            }

            Section {
                LabeledContent {
                    Button("Spustiť sprievodcu znova") {
                        NotificationCenter.default.post(name: Onboarding.restartNotification, object: nil)
                        openWindow(id: OnboardingWindow.id)
                    }
                } label: {
                    Text("Sprievodca Chevron7")
                    Text("Rozšírenia pre Safari a Chrome, Finder a prehľad funkcií")
                }
            } header: {
                Label("Sprievodca", systemImage: "sparkles")
                    .labelStyle(ChevronSectionLabelStyle())
            } footer: {
                Text("Po novej inštalácii sa sprievodca otvorí automaticky. Každé rozšírenie zapnete sami.")
            }
            DocumentFolderSettings()
        }
    }
}
