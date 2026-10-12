// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7WebBridge
import Foundation

/// What the person sees once a portal request ends. The texts name a local file path at
/// most, never a portal URL, because those carry the session token.
struct PortalSigningAlert: Equatable {
    enum Style: Equatable {
        case informational
        case warning
    }

    enum Action: Equatable {
        case retry
        case showInFinder(URL)
        case dismiss
    }

    struct Button: Equatable {
        let title: String
        let action: Action
    }

    static let uploadedTitle = "Podpísané a odoslané na portál."
    static let expiredTitle = "Odkaz na podpis medzičasom vypršal."

    let style: Style
    let title: String
    let detail: String?
    /// In `NSAlert` order: the first is the default button.
    let buttons: [Button]

    /// Nil for a cancel in the panel: the person closed it, and the Safari path stays
    /// silent then too. Every other failure the coordinator throws (busy, too large,
    /// unreadable) happens before the panel opens, so it gets an alert.
    static func make(for outcome: PortalSigningService.Outcome, canRetry: Bool) -> PortalSigningAlert? {
        let ok = Button(title: "OK", action: .dismiss)
        switch outcome {
        case .uploaded:
            return PortalSigningAlert(style: .informational, title: uploadedTitle, detail: nil, buttons: [ok])
        case .failed(let message) where message == WebSigningBridge.cancelledMessage:
            return nil
        case .refused(let message), .failed(let message):
            return PortalSigningAlert(style: .warning, title: message, detail: nil, buttons: [ok])
        case .uploadFailed(let message, let keptAt, let expired):
            let finder = Button(title: "Zobraziť vo Finderi", action: .showInFinder(keptAt))
            let kept = "Podpísaný dokument je uložený v \(keptAt.path)."
            if expired {
                return PortalSigningAlert(style: .warning, title: expiredTitle,
                                          detail: kept + " Otvorte žiadosť na portáli znova.",
                                          buttons: [finder, ok])
            }
            let retry = canRetry ? [Button(title: "Skúsiť znova", action: .retry)] : []
            return PortalSigningAlert(style: .warning, title: message, detail: kept,
                                      buttons: retry + [finder, Button(title: "Zavrieť", action: .dismiss)])
        }
    }
}

/// Runs a portal link through `PortalSigningService` and shows how it ended. A thin shell
/// over `PortalSigningAlert`; the panel raises itself, so nothing here opens the main window.
@MainActor
enum PortalSigningPresenter {
    static func open(_ url: URL, with service: PortalSigningService) {
        Task { @MainActor in
            present(await service.open(url), service: service)
        }
    }

    private static func present(_ outcome: PortalSigningService.Outcome, service: PortalSigningService) {
        guard let model = PortalSigningAlert.make(for: outcome, canRetry: service.canRetryUpload) else { return }
        let alert = NSAlert()
        alert.alertStyle = model.style == .informational ? .informational : .warning
        alert.messageText = model.title
        alert.informativeText = model.detail ?? ""
        for button in model.buttons {
            let added = alert.addButton(withTitle: button.title)
            if button.action == .dismiss, model.buttons.count > 1 { added.keyEquivalent = "\u{1b}" }
        }
        // The panel handed activation back to Safari when it closed, and an accessory
        // app's alert would otherwise open behind it.
        NSApp.activate()
        let response = alert.runModal()
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard model.buttons.indices.contains(index) else { return }
        switch model.buttons[index].action {
        case .retry:
            Task { @MainActor in
                present(await service.retryUpload(), service: service)
            }
        case .showInFinder(let keptAt):
            NSWorkspace.shared.activateFileViewerSelecting([keptAt])
        case .dismiss:
            break
        }
    }
}
