// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation

/// The Basic EZZK flow: one account on the live register, no environment picker.
@MainActor
enum EZZKConnection {
    enum Result: Equatable {
        case connected
        case failed(String)
    }

    static func isConnected(mode: AppSettings.EZZKMode, hasStoredCredentials: Bool) -> Bool {
        mode == .production && hasStoredCredentials
    }

    /// The environment picker reaches the live register only through the same
    /// confirmation as "Pripojiť k EZZK": stored production credentials would otherwise
    /// make the switch a silent connection with legal effect.
    static func pickerNeedsConfirmation(from current: AppSettings.EZZKMode, to newMode: AppSettings.EZZKMode) -> Bool {
        newMode == .production && current != .production
    }

    /// The settings with an empty account name or IČO taken from the active profile, or nil
    /// when there is nothing to take. A value the person typed is never replaced.
    nonisolated static func fillingAccount(_ settings: AppSettings) -> AppSettings? {
        guard let profile = settings.profiles.first(where: { $0.id == settings.activeProfileID }) else { return nil }
        func isEmpty(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var filled = settings
        // The name the clause uses, which is what EZZK compares with the account.
        if isEmpty(settings.ezzkPersonName) { filled.ezzkPersonName = EZZKEvidenceNumberPolicy.personName(for: profile) }
        if isEmpty(settings.ezzkICO) { filled.ezzkICO = profile.ico.trimmingCharacters(in: .whitespacesAndNewlines) }
        return filled.ezzkPersonName == settings.ezzkPersonName && filled.ezzkICO == settings.ezzkICO ? nil : filled
    }

    /// Switches to the live register and signs in. A refused login restores the mode the
    /// person had, so a typo never leaves them on production without an account.
    static func connect(store: AppSettingsStore, login: String, password: String) async -> Result {
        let controller = store.ezzkAccountController
        // Switching the mode now would abandon the sign-in EZZK is still verifying.
        guard controller.state != .verifying else { return .failed(verifyingMessage) }
        let previous = controller.mode
        store.settings.ezzkMode = .production
        controller.setMode(.production)
        await controller.signIn(login: login, password: password)
        if case .signedIn = controller.state { return .connected }
        let message: String = if case .failed(let text) = controller.state {
            text
        } else {
            "Pripojenie k EZZK sa nepodarilo."
        }
        store.settings.ezzkMode = previous
        controller.setMode(previous)
        return .failed(message)
    }

    static let verifyingMessage = "Overenie v EZZK ešte prebieha, počkajte na jeho výsledok."

    /// Drops the saved login and keeps the live register selected: a conversion then
    /// stops with a login error instead of quietly running without legal effect.
    static func disconnect(store: AppSettingsStore) {
        store.ezzkAccountController.signOut()
    }
}
