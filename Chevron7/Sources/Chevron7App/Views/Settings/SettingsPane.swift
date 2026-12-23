// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

/// One entry of the Settings sidebar, in sidebar order.
enum SettingsPane: String, CaseIterable, Identifiable {
    case profile, ezzk, signing, mobile, browserFinder, assistants, ai, general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .profile: "Profil advokáta"
        case .ezzk: "EZZK"
        case .signing: "Podpisovanie"
        case .mobile: "Mobil a eIdentita"
        case .browserFinder: "Prehliadač a Finder"
        case .assistants: "Asistenti AI"
        case .ai: "AI a učenie"
        case .general: "Všeobecné"
        }
    }

    var subtitle: String {
        switch self {
        case .profile: "Údaje advokáta do doložky a záznamu o konverzii"
        case .ezzk: "Evidencia zaručených konverzií"
        case .signing: "Grafické podpisy, časová pečiatka a formát PDF/A"
        case .mobile: "Podpis občianskym preukazom cez iPhone a eIdentitu"
        case .browserFinder: "Podpisovanie z prehliadačov a kontextovej ponuky Findera"
        case .assistants: "Overte podpisy v PDF alebo ASiC-E z chatu. Každý podpis potvrdíte osobne v Chevron7."
        case .ai: "Detekcia bezpečnostných prvkov a učenie na tomto Macu"
        case .general: "Naposledy otvorené dokumenty a sprievodca aplikáciou"
        }
    }

    var symbol: String {
        switch self {
        case .profile: "person.text.rectangle.fill"
        case .ezzk: "building.columns.fill"
        case .signing: "signature"
        case .mobile: "iphone.radiowaves.left.and.right"
        case .browserFinder: "safari.fill"
        case .assistants: "puzzlepiece.extension.fill"
        case .ai: "eye.fill"
        case .general: "gearshape.fill"
        }
    }

    /// Prehliadač a Finder while another copy of Chevron7 can be trashed (its Safari
    /// extension can break signing on portals, and only that pane offers to trash it),
    /// else the remembered pane, else EZZK while it is not connected (the one step
    /// every advocate needs), else the profile.
    static func initial(stored: String, ezzkConnected: Bool, hasOtherAppCopies: Bool = false) -> SettingsPane {
        if hasOtherAppCopies { return .browserFinder }
        if let pane = SettingsPane(rawValue: stored) { return pane }
        return ezzkConnected ? .profile : .ezzk
    }
}
