// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

struct GeneralSettingsPane: View {
    @Bindable var settingsStore: AppSettingsStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.checkForUpdates) private var checkForUpdates

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    var body: some View {
        SettingsPaneForm(pane: .general, pills: []) {
            SettingsGroup(section: .recents) {
                Toggle("Pamätať naposledy otvorené dokumenty", isOn: $settingsStore.settings.retainRecentDocuments)
            } footer: {
                Text("Po reštarte môžete znova otvoriť posledných osem dokumentov. V zozname sa ukladajú iba odkazy na súbory.")
            }

            SettingsGroup(section: .guide) {
                LabeledContent {
                    Button("Spustiť sprievodcu znova") {
                        NotificationCenter.default.post(name: Onboarding.restartNotification, object: nil)
                        openWindow(id: OnboardingWindow.id)
                    }
                } label: {
                    Text("Sprievodca Chevron7")
                    Text("Rozšírenia pre Safari a Chrome, Finder a prehľad funkcií")
                }
            } footer: {
                Text("Po novej inštalácii sa sprievodca otvorí automaticky. Každé rozšírenie zapnete sami.")
            }

            SettingsGroup(section: .updates) {
                LabeledContent {
                    Button("Skontrolovať…") { checkForUpdates?() }
                        .disabled(checkForUpdates == nil)
                        .accessibilityLabel("Skontrolovať aktualizácie")
                } label: {
                    Text("Chevron7 \(version)")
                    if checkForUpdates == nil { Text("Táto zostava sa neaktualizuje sama.") }
                }
            }
        }
    }
}
