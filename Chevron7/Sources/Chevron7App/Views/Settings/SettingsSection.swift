// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation

/// Every group of rows in Settings, in the order the panes show them. A link and a search
/// result both land on one of these, so a row that moves takes its links along.
enum SettingsSection: String, CaseIterable, Identifiable {
    case signatures, timestamp, pdfa, documentChoices, timestampConnection, customTimestamps
    case profile, ezzkAccount, clientValidation, detection
    case ezzkEnvironment, recordFirst, ezzkLookup, detectionModel
    case phone, nearbyPhone, sharedDocuments, phoneApps, avmServer
    case otherCopies, safari, chrome, portalCopies, finder, macServices
    case assistant, assistantAccess
    case recents, guide, updates

    var id: String { rawValue }

    var pane: SettingsPane {
        switch self {
        case .signatures, .timestamp, .pdfa, .documentChoices, .timestampConnection, .customTimestamps: .signing
        case .profile, .ezzkAccount, .clientValidation, .detection,
             .ezzkEnvironment, .recordFirst, .ezzkLookup, .detectionModel: .conversion
        case .phone, .nearbyPhone, .sharedDocuments, .phoneApps, .avmServer: .mobile
        case .otherCopies, .safari, .chrome, .portalCopies, .finder, .macServices: .browserFinder
        case .assistant, .assistantAccess: .assistants
        case .recents, .guide, .updates: .general
        }
    }

    /// Under the pane's "Podrobnosti" row.
    var isDetail: Bool {
        switch self {
        case .timestampConnection, .customTimestamps, .ezzkEnvironment, .recordFirst, .ezzkLookup,
             .detectionModel, .avmServer, .macServices: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .signatures: "Vizuálny podpis"
        case .timestamp: "Časová pečiatka"
        case .pdfa: "Prevod do PDF/A"
        case .documentChoices: "Voľby pri dokumente"
        case .timestampConnection: "Pripojenie k službe pečiatok"
        case .customTimestamps: "Vlastné služby časovej pečiatky"
        case .profile: "Kto konverziu vykonáva"
        case .ezzkAccount: "Účet EZZK"
        case .clientValidation: "Overenie podpisov klienta"
        case .detection: "Hľadanie pečiatok a podpisov v skene"
        case .ezzkEnvironment: "Prostredie EZZK"
        case .recordFirst: "Postup od 1. 1. 2027 vopred"
        case .ezzkLookup: "Vyhľadať záznam v EZZK"
        case .detectionModel: "Iný model na hľadanie prvkov"
        case .phone: "Podpis mobilom"
        case .nearbyPhone: "Chevron7 na iPhone"
        case .sharedDocuments: "Spoločné dokumenty"
        case .phoneApps: "Ďalšie aplikácie cez QR kód"
        case .avmServer: "Server Autogram v mobile"
        case .otherCopies: "Ďalšie kópie Chevron7"
        case .safari: "Safari"
        case .chrome: "Chrome a ďalšie prehliadače"
        case .portalCopies: "Kópie dokumentov z portálov"
        case .finder: "Finder"
        case .macServices: "Služby macOS"
        case .assistant: "Pripojiť asistenta"
        case .assistantAccess: "Prístup k dokumentom"
        case .recents: "Naposledy otvorené dokumenty"
        case .guide: "Sprievodca"
        case .updates: "Aktualizácie"
        }
    }

    var symbol: String {
        switch self {
        case .signatures: "signature"
        case .timestamp: "clock.badge.checkmark"
        case .pdfa: "doc.badge.gearshape"
        case .documentChoices: "sidebar.trailing"
        case .timestampConnection: "bolt.horizontal.circle"
        case .customTimestamps: "clock.badge"
        case .profile: "person.text.rectangle"
        case .ezzkAccount: "person.badge.key"
        case .clientValidation: "checkmark.shield"
        case .detection: "viewfinder"
        case .ezzkEnvironment: "building.columns"
        case .recordFirst: "calendar"
        case .ezzkLookup: "magnifyingglass"
        case .detectionModel: "cpu"
        case .phone: "iphone.gen3.radiowaves.left.and.right"
        case .nearbyPhone: "laptopcomputer.and.iphone"
        case .sharedDocuments: "folder"
        case .phoneApps: "qrcode"
        case .avmServer: "server.rack"
        case .otherCopies: "square.on.square"
        case .safari: "safari"
        case .chrome: "globe"
        case .portalCopies: "tray.and.arrow.down"
        case .finder: "folder"
        case .macServices: "arrow.clockwise"
        case .assistant: "link"
        case .assistantAccess: "lock.shield"
        case .recents: "clock.arrow.circlepath"
        case .guide: "sparkles"
        case .updates: "arrow.down.circle"
        }
    }

    /// Row labels, everyday words and technical ones a person may type instead of the title,
    /// including rows that sit in a sheet the section opens.
    var keywords: String {
        switch self {
        case .signatures: "grafické podpisy obrázok parafa pečiatka png jpeg jpg moje podpisy vlastnoručný pridať premenovať názov odstránené"
            + (PhoneSync.isAvailable ? " iphone ipad synchronizácia" : "")
        case .timestamp: "časovú pečiatku vydáva tsa qts sectigo bosa disig kvalifikovaná"
        case .pdfa: "pdfa zachovať text previesť na obrázky vektorová rasterizovaná sken archív"
        case .documentChoices: "formát pades xades asic asice kontajner certifikát karta vizuálny podpis pečiatka predvolené dávka"
        case .timestampConnection: "tsa časová pečiatka adresa otestovať spojenie test server url"
        case .customTimestamps: "tsa časová pečiatka server adresa url pridať"
        case .profile: "profil advokát osoba meno priezvisko funkcia sak ičo kancelária právnická osoba doložka"
        case .ezzkAccount: "evidencia prihlásenie prihlasovacie meno heslo ičo odosielanie záznamov pripojiť odpojiť register"
        case .clientValidation: "kvalifikovaná služba validácie validácia disig ardaco nfqes elektronický dokument"
        case .detection: "pečiatka podpis ai detekcia apple intelligence učenie učiť dataset príklady trénovanie vlastný detektor bezpečnostné prvky vymazať exportovať create ml pripomínať"
        case .ezzkEnvironment: "demo test testovacia ostrá evidencia skúšobný režim produkcia evidenčné čísla vyžiadať"
        case .recordFirst: "2027 formulár 1.2 nový postup skúsiť"
        case .ezzkLookup: "overenie záznamu evidenčné číslo"
        case .detectionModel: "ai omlx ollama openai api kľúč prompt cloud server endpoint model navyše"
        case .phone: "občiansky preukaz nfc eid telefón iphone ponúkať"
        case .nearbyPhone: "spárovať párovanie spárovaný zabudnúť bez qr lokálna sieť"
        case .sharedDocuments: "icloud priečinok iphone mac synchronizácia"
        case .phoneApps: "qr autogram v mobile eidentita štátna aplikácia portál kľúč id organizácie občiansky preukaz odstrániť"
        case .avmServer: "avm adresa url"
        case .otherCopies: "staršia verzia kôš duplicitná -200"
        case .safari: "prehliadač rozšírenie prepojenie portál slovensko.sk položky pri prihlásení"
        case .chrome: "edge brave arc vivaldi rozšírenie prepojenie prehliadač obchod"
        case .portalCopies: "kam sa ukladá uložiť priečinok kôš kópia lokálne safari chrome prehliadač"
        case .finder: "rýchla akcia quick action pravé tlačidlo asic asice kontajner dvojklik otvárať predvolená aplikácia"
        case .macServices: "obnoviť rýchla akcia chýba finder oprava"
        case .assistant: "codex claude mcp plugin chat skill"
        case .assistantAccess: "súkromie priečinok mcp poskytovateľ"
        case .recents: "história nedávne súkromie pamätať"
        case .guide: "sprievodca návod prvé spustenie pomoc spustiť znova"
        case .updates: "verzia nová aktualizácia skontrolovať update"
        }
    }

    /// Sections this build or moment does not show, which search must not offer.
    static func available(nearbyPhone: Bool = NearbyVerification.isAvailable, otherCopies: Bool,
                          now: Date = Date()) -> [SettingsSection] {
        allCases.filter { section in
            switch section {
            case .nearbyPhone: nearbyPhone
            case .otherCopies: otherCopies
            case .recordFirst: now < ZakoRegime.recordFirstFrom
            default: true
            }
        }
    }

    /// Every typed word must appear, in any case and with or without diacritics.
    /// Sections whose title matches come first.
    static func search(_ query: String, in sections: [SettingsSection]) -> [SettingsSection] {
        let words = folded(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let hits = sections.filter { section in
            let text = folded("\(section.title) \(section.pane.title) \(section.keywords)")
            return words.allSatisfy { text.contains($0) }
        }
        let byTitle = hits.filter { section in
            let title = folded(section.title)
            return words.allSatisfy { title.contains($0) }
        }
        return byTitle + hits.filter { !byTitle.contains($0) }
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "sk_SK"))
            .replacingOccurrences(of: "pdf/a", with: "pdfa")
    }
}

/// Where Settings should open: a pane, and the section to scroll to and mark.
struct SettingsTarget: Equatable {
    let pane: SettingsPane
    var section: SettingsSection?

    init(pane: SettingsPane) { self.pane = pane }

    init(section: SettingsSection) {
        pane = section.pane
        self.section = section
    }
}

/// One request to show a section. The token makes a second request for the same section count.
struct SettingsFocus: Equatable {
    let section: SettingsSection
    private let token = UUID()

    init(_ section: SettingsSection) { self.section = section }
}
