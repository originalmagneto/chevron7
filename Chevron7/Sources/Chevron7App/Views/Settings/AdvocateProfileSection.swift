// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import SwiftUI

extension AdvocateProfile {
    var displayName: String {
        fullName.isEmpty ? officeName : fullName
    }
}

/// Who performs the conversion: the clause and the conversion record take the active profile.
struct AdvocateProfileSection: View {
    @Bindable var settingsStore: AppSettingsStore
    @State private var editingID: UUID?
    @State private var profileToDelete: UUID?

    private var profiles: [AdvocateProfile] { settingsStore.settings.profiles }
    private var activeID: UUID? { settingsStore.settings.activeProfileID }

    var body: some View {
        SettingsGroup(section: .profile) {
            if profiles.isEmpty {
                Text("Pridajte osobu, ktorá konverzie vykonáva.").foregroundStyle(.secondary)
            }
            ForEach(profiles) { profile in
                profileRow(profile)
            }
            if let index = profiles.firstIndex(where: { $0.id == editingID }) {
                fields($settingsStore.settings.profiles[index])
            }
            HStack(spacing: 8) {
                Button("Pridať osobu…") { addProfile() }
                if profiles.count > 1, let editingID {
                    Button("Odstrániť…", role: .destructive) { profileToDelete = editingID }
                        .accessibilityLabel("Odstrániť osobu")
                }
                Spacer()
                if let editingID, editingID != activeID {
                    Button("Nastaviť ako aktívnu") {
                        settingsStore.settings.activeProfileID = editingID
                    }
                }
            }
        } footer: {
            Text("Údaje sa použijú v doložke aj v zázname o konverzii.")
        }
        .onAppear { editingID = editingID ?? activeID ?? profiles.first?.id }
        .confirmationDialog("Odstrániť túto osobu?",
                            isPresented: Binding(get: { profileToDelete != nil },
                                                 set: { if !$0 { profileToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Odstrániť osobu", role: .destructive) { deleteProfile() }
            Button("Zrušiť", role: .cancel) { profileToDelete = nil }
        } message: {
            Text("Osoba a jej údaje sa odstránia z Chevron7. Hotové konverzie sa nezmenia.")
        }
    }

    /// The stored office address has no field: nothing in the app reads it.
    @ViewBuilder
    private func fields(_ profile: Binding<AdvocateProfile>) -> some View {
        TextField("Meno a priezvisko", text: profile.fullName, prompt: Text("JUDr. Meno Priezvisko"))
        TextField("Funkcia", text: profile.position, prompt: Text("advokát"))
        TextField("Evidenčné číslo SAK", text: profile.registrationNumber, prompt: Text("1234"))
        TextField("IČO kancelárie", text: profile.ico, prompt: Text("IČO"))
        TextField("Názov kancelárie", text: profile.officeName, prompt: Text("Advokátska kancelária…"))
        Toggle("Právnická osoba (kancelária)", isOn: profile.isLegalEntity)
    }

    private func profileRow(_ profile: AdvocateProfile) -> some View {
        let isActive = profile.id == activeID
        let isEditing = profile.id == editingID
        return Button {
            editingID = profile.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(isEditing ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(profile.displayName.isEmpty ? "Nová osoba" : profile.displayName)
                    if !profile.officeName.isEmpty, profile.officeName != profile.displayName {
                        Text(profile.officeName).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isActive {
                    StatusPill(model: StatusPillModel(tone: .ok, text: "Aktívna"))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isEditing ? .isSelected : [])
    }

    private func addProfile() {
        let profile = AdvocateProfile()
        settingsStore.settings.profiles.append(profile)
        if settingsStore.settings.activeProfileID == nil {
            settingsStore.settings.activeProfileID = profile.id
        }
        editingID = profile.id
    }

    private func deleteProfile() {
        guard let id = profileToDelete else { return }
        settingsStore.settings.profiles.removeAll { $0.id == id }
        if settingsStore.settings.activeProfileID == id {
            settingsStore.settings.activeProfileID = settingsStore.settings.profiles.first?.id
        }
        editingID = settingsStore.settings.activeProfileID
        profileToDelete = nil
    }
}
