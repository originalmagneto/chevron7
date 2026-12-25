// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import Foundation
import Observation
import UserNotifications

/// A stored record-first conversion the advocate asked to finish (a notification, the sidebar,
/// the Register). Kept until the main window takes it, as `ExternalDocumentOpen` does for files.
@MainActor
@Observable
final class PendingConversionOpen {
    private(set) var requestCount = 0
    private var requested: UUID?

    func request(_ id: UUID) {
        requested = id
        requestCount += 1
    }

    func take() -> UUID? {
        defer { requested = nil }
        return requested
    }
}

/// macOS notifications for the record-first watcher, for files signed from Finder and for documents
/// from another device. The center has one delegate, so all live here. Created only by the app model: the
/// notification center cannot be used from the test process.
@MainActor
final class RecordFirstNotifier: NSObject, RecordFirstNotifying, FileSigningNotifying, DocumentArrivalNotifying,
                                 UNUserNotificationCenterDelegate {
    nonisolated static let categoryIdentifier = "record-first"
    nonisolated static let recordIDKey = "recordID"
    nonisolated static let fileSigningCategory = "file-signing"
    nonisolated static let outputsKey = "outputs"
    /// Also the identifier: a newer number replaces the older one.
    nonisolated static let documentsCategory = "documents-arrived"

    private let center = UNUserNotificationCenter.current()
    private let open: PendingConversionOpen
    private var askedForAuthorization = false
    /// Shows Dokumenty after a click.
    var openDocuments: () -> Void = {}

    init(open: PendingConversionOpen) {
        self.open = open
        super.init()
        center.delegate = self
    }

    func requestAuthorizationIfNeeded() {
        guard !askedForAuthorization else { return }
        askedForAuthorization = true
        let center = center
        Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
    }

    func recordProcessed(_ pending: RecordFirstPending) {
        let text = RecordFirstPendingPresentation.processedNotification(pending)
        post(id: pending.recordID, title: text.title, body: text.body)
    }

    func recordRejected(_ pending: RecordFirstPending, code: Int?, description: String?) {
        let text = RecordFirstPendingPresentation.rejectedNotification(pending, code: code, description: description)
        post(id: pending.recordID, title: text.title, body: text.body)
    }

    private func post(id: UUID, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.categoryIdentifier
        content.userInfo = [Self.recordIDKey: id.uuidString]
        let request = UNNotificationRequest(identifier: "record-first-\(id.uuidString)", content: content, trigger: nil)
        let center = center
        Task {
            // Asked here too, for a conversion that waited across a restart.
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            try? await center.add(request)
        }
    }

    /// Asks once for permission; false when notifications stay off, so the panel shows the result.
    func notifyFilesSigned(title: String, body: String, outputs: [URL]) async -> Bool {
        let center = center
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            status = await center.notificationSettings().authorizationStatus
        }
        guard status == .authorized || status == .provisional else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.fileSigningCategory
        content.userInfo = [Self.outputsKey: outputs.map(\.path)]
        let request = UNNotificationRequest(identifier: "file-signing-\(UUID().uuidString)", content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Documents from another device

    /// Says how many, never which.
    nonisolated static func documentsArrivedText(_ count: Int) -> (title: String, body: String) {
        ("\(DocumentArrivals.phrase(count)) na podpis", "Nájdete \(count == 1 ? "ho" : "ich") v Dokumentoch v Chevron7.")
    }

    func documentNotificationsAllowed() async -> Bool? {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: nil
        case .authorized, .provisional: true
        default: false
        }
    }

    func askForDocumentNotifications() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func notifyDocumentsArrived(_ count: Int) async {
        let content = UNMutableNotificationContent()
        (content.title, content.body) = Self.documentsArrivedText(count)
        content.sound = .default
        content.categoryIdentifier = Self.documentsCategory
        try? await center.add(UNNotificationRequest(identifier: Self.documentsCategory, content: content, trigger: nil))
    }

    func clearDocumentsArrived() {
        center.removeDeliveredNotifications(withIdentifiers: [Self.documentsCategory])
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// In front of the person the number at Dokumenty is enough.
    nonisolated static func presentation(for category: String) -> UNNotificationPresentationOptions {
        category == documentsCategory ? [] : [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        Self.presentation(for: notification.request.content.categoryIdentifier)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if response.notification.request.content.categoryIdentifier == Self.fileSigningCategory {
            // Files signed from Finder: show them there, not the main window.
            let paths = info[Self.outputsKey] as? [String] ?? []
            let urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !urls.isEmpty else { return }
            await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            return
        }
        if response.notification.request.content.categoryIdentifier == Self.documentsCategory {
            await MainActor.run {
                AppDelegate.becomeRegularApp()
                AppDelegate.openMainWindowIfNeeded(bringToFront: true)
                NSApp.activate()
                self.openDocuments()
            }
            return
        }
        guard let raw = info[Self.recordIDKey] as? String, let id = UUID(uuidString: raw) else { return }
        await MainActor.run {
            AppDelegate.becomeRegularApp()
            AppDelegate.openMainWindowIfNeeded(bringToFront: true)
            NSApp.activate()
            self.open.request(id)
        }
    }
}
