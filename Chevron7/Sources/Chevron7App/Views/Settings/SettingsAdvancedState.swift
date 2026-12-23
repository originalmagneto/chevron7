// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation

/// Whether a pane's "Podrobnosti" hold a value other than the default. They then open by
/// themselves, so no hidden value changes signing or EZZK.
enum SettingsAdvancedState {
    static func signingIsActive(_ settings: AppSettings) -> Bool {
        settings.customTSAServers.contains(settings.selectedTSAURL)
    }

    static func conversionIsActive(_ settings: AppSettings, now: Date = Date()) -> Bool {
        settings.ezzkMode == .test || aiProviderIsActive(settings)
            // From that date the preview changes nothing and its section is gone.
            || (settings.zakoRecordFirstPreview && now < ZakoRegime.recordFirstFrom)
    }

    static func avmServerIsActive(_ settings: AppSettings) -> Bool {
        trimmed(settings.avmBaseURL) != AVMClient.publicBaseURL.absoluteString
    }

    static func aiProviderIsActive(_ settings: AppSettings) -> Bool {
        switch settings.aiMode {
        case .omlxLocal, .ollamaLocal, .customAPIKey: true
        case .builtInOnDevice, .disabled: false
        }
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
