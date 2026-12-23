// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

/// One entry of the Settings sidebar, in sidebar order: places named after the work.
enum SettingsPane: String, CaseIterable, Identifiable {
    case signing, conversion, mobile, browserFinder, assistants, general

    var id: String { rawValue }

    /// The remembered pane, also under a key from before the six panes (`settings.selectedPane`).
    init?(stored: String) {
        switch stored {
        case "profile", "ezzk", "ai": self = .conversion
        default: self.init(rawValue: stored)
        }
    }

    var title: String {
        switch self {
        case .signing: "Podpisovanie"
        case .conversion: "Zaručená konverzia"
        case .mobile: "iPhone a mobil"
        case .browserFinder: "Safari, Chrome a Finder"
        case .assistants: "Asistenti AI"
        case .general: "Všeobecné"
        }
    }

    var subtitle: String {
        switch self {
        case .signing: "Grafické podpisy, časová pečiatka a PDF/A"
        case .conversion: "Kto konvertuje, účet EZZK a kontrola skenov"
        case .mobile: "Podpis občianskym preukazom a spoločné dokumenty"
        case .browserFinder: "Podpisovanie na portáloch a priamo zo súborov"
        case .assistants: "Overte podpisy v PDF alebo ASiC-E z chatu. Každý podpis potvrdíte osobne v Chevron7."
        case .general: "Nedávne dokumenty, sprievodca a aktualizácie"
        }
    }

    var symbol: String {
        switch self {
        case .signing: "signature"
        case .conversion: "checkmark.seal.fill"
        case .mobile: "iphone.radiowaves.left.and.right"
        case .browserFinder: "safari.fill"
        case .assistants: "puzzlepiece.extension.fill"
        case .general: "gearshape.fill"
        }
    }

    /// Safari, Chrome a Finder while another copy of Chevron7 can be trashed (its Safari
    /// extension can break signing on portals, and only that pane offers to trash it),
    /// else the remembered pane, else Podpisovanie.
    static func initial(stored: String, hasOtherAppCopies: Bool = false) -> SettingsPane {
        hasOtherAppCopies ? .browserFinder : SettingsPane(stored: stored) ?? .signing
    }
}
