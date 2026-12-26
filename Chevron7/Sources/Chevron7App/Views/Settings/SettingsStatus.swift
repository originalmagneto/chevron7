// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation

/// One status capsule in a Settings pane header.
struct StatusPillModel: Equatable {
    enum Tone: Equatable {
        /// Works.
        case ok
        /// Needs the person to act.
        case attention
        /// Switched off.
        case off
        /// Neutral information.
        case info
    }

    let tone: Tone
    let text: String
}

/// Header pills of each pane, read from state that already exists. Nothing here
/// talks to a service.
enum SettingsStatus {
    static func profile(_ settings: AppSettings) -> [StatusPillModel] {
        guard let active = settings.profiles.first(where: { $0.id == settings.activeProfileID }) else {
            return [StatusPillModel(tone: .attention, text: "Chýba, kto konvertuje")]
        }
        let name = active.displayName.isEmpty ? "Nová osoba" : active.displayName
        return [StatusPillModel(tone: .info, text: name)]
    }

    static func ezzk(mode: AppSettings.EZZKMode, state: EZZKAccountController.State,
                     hasStoredCredentials: Bool, productionAllowed: Bool, backgroundPaused: Bool = false) -> [StatusPillModel] {
        if backgroundPaused {
            return [StatusPillModel(tone: .attention, text: "Odhlásenie zlyhalo"),
                    StatusPillModel(tone: .attention, text: "Odosielanie na pozadí pozastavené")]
        }
        var pills: [StatusPillModel]
        switch mode {
        case .demo:
            pills = [StatusPillModel(tone: .info, text: "Skúšobný režim, bez zápisu do evidencie")]
        case .test:
            pills = [StatusPillModel(tone: .info, text: "Testovacia evidencia"),
                     hasStoredCredentials
                        ? StatusPillModel(tone: .ok, text: "Prihlásené")
                        : StatusPillModel(tone: .attention, text: "Neprihlásené")]
        case .production:
            if hasStoredCredentials {
                pills = [StatusPillModel(tone: .ok, text: "Pripojené"),
                         productionAllowed
                            ? StatusPillModel(tone: .ok, text: "Odosielanie zapnuté")
                            : StatusPillModel(tone: .off, text: "Odosielanie zamknuté")]
            } else {
                pills = [StatusPillModel(tone: .attention, text: "Nepripojené")]
            }
        }
        if case .failed = state {
            pills.append(StatusPillModel(tone: .attention, text: "Prihlásenie zlyhalo"))
        }
        return pills
    }

    static func signing(_ settings: AppSettings) -> [StatusPillModel] {
        let active = settings.activeTSA
        var pills = [StatusPillModel(tone: .info, text: active.name)]
        if TimestampAuthority.qualifiedURLs.map(\.absoluteString).contains(active.url) {
            pills.append(StatusPillModel(tone: .ok, text: "Kvalifikovaná"))
        } else if settings.activeTSAQualificationIsUnverified {
            pills.append(StatusPillModel(tone: .attention, text: "Kvalifikácia neoverená"))
        }
        return pills
    }

    static func mobile(mobileSigningEnabled: Bool, eidentitaKeyStored: Bool,
                       eidentitaUserID: String) -> [StatusPillModel] {
        let phone = mobileSigningEnabled
            ? StatusPillModel(tone: .ok, text: "Podpis mobilom zapnutý")
            : StatusPillModel(tone: .off, text: "Podpis mobilom vypnutý")
        let text = eidentita(keyStored: eidentitaKeyStored, userID: eidentitaUserID)
        let tone: StatusPillModel.Tone = switch text {
        case eidentitaReady: .ok
        case eidentitaMissing: .off
        default: .attention
        }
        let eidentita = StatusPillModel(tone: tone, text: "eIdentita \(text.lowercased())")
        return [phone, eidentita]
    }

    private static let eidentitaReady = "Pripravená"
    private static let eidentitaMissing = "Nenastavená"

    static func eidentita(keyStored: Bool, userID: String) -> String {
        let hasUserID = !userID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return switch (keyStored, hasUserID) {
        case (true, true): eidentitaReady
        case (false, false): eidentitaMissing
        default: "Nedokončená"
        }
    }

    /// Which Autogram portal eIdentita documents go to.
    static func eidentitaPortal(_ settings: AppSettings) -> String {
        switch settings.agpBaseURLValue.host() {
        case AGPClient.stagingBaseURL.host(): "testovací portál"
        case AGPClient.productionBaseURL.host(): "ostrý portál"
        case let host: "portál \(host ?? "bez adresy")"
        }
    }

    static func browserFinder(agent: WebBridgeAgentService.Status,
                              quickAction: QuickActionVisibility,
                              otherCopies: Int = 0,
                              safariExtension: SafariExtensionStatus = .unknown,
                              chromium: ChromiumIntegration.Summary = .noBrowser) -> [StatusPillModel] {
        let safari: StatusPillModel = switch agent {
        case .enabled: StatusPillModel(tone: .ok, text: "Safari prepojené")
        case .unsignedBuild: StatusPillModel(tone: .off, text: "Safari: vývojárska zostava")
        default: StatusPillModel(tone: .attention, text: "Safari nie je prepojené")
        }
        let finder: StatusPillModel = switch quickAction {
        case .visible: StatusPillModel(tone: .ok, text: "Rýchla akcia vo Finderi")
        case .hiddenInFinder: StatusPillModel(tone: .attention, text: "Rýchla akcia je vo Finderi vypnutá")
        case .notInstalled: StatusPillModel(tone: .attention, text: "Rýchla akcia chýba")
        }
        var pills = [safari, finder]
        // Chrome is opt-in: shown once set up, never as a gap to fill.
        switch chromium {
        case .installed: pills.insert(StatusPillModel(tone: .ok, text: "Chrome prepojené"), at: 1)
        case .needsUpdate: pills.insert(StatusPillModel(tone: .attention, text: "Prepojenie s Chrome treba obnoviť"), at: 1)
        case .noBrowser, .notInstalled: break
        }
        if safariExtension == .disabled {
            pills.insert(StatusPillModel(tone: .attention, text: "Rozšírenie v Safari vypnuté"), at: 0)
        }
        if otherCopies > 0 {
            pills.insert(StatusPillModel(tone: .attention,
                                         text: otherCopies == 1 ? "Ďalšia kópia Chevron7" : "Ďalšie kópie Chevron7: \(otherCopies)"),
                         at: 0)
        }
        return pills
    }
}
