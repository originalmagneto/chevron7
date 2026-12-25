// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import Foundation

/// macOS notifications about documents from another device.
@MainActor
protocol DocumentArrivalNotifying: AnyObject {
    /// Nil until the person decided, whichever notification the question was about.
    func documentNotificationsAllowed() async -> Bool?
    /// Returns once the person answered.
    func askForDocumentNotifications() async
    func notifyDocumentsArrived(_ count: Int) async
    func clearDocumentsArrived()
}

/// Looks into the shared folder while a regular Chevron7 runs, also when Dokumenty are not on screen.
@MainActor
@Observable
final class DocumentWatcher {
    static let tick: Duration = .seconds(30)
    static let folderKey = "phoneOutput.folder"
    static let stateKey = "documents.arrivals"
    static let askedKey = "documents.askedForNotifications"

    let inbox: DocumentInbox
    /// The system's question is on screen.
    private(set) var isAsking = false
    /// Counts clicks on the notification. The main window takes the last one.
    private(set) var openRequests = 0
    @ObservationIgnored let isActive: () -> Bool
    @ObservationIgnored private let isBusy: () -> Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private weak var notifier: DocumentArrivalNotifying?
    @ObservationIgnored private let shelf: DocumentShelf
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var openRequested = false
    @ObservationIgnored private var announced = false

    init(notifier: DocumentArrivalNotifying?, defaults: UserDefaults = .standard,
         isActive: @escaping () -> Bool = { NSApp.isActive }, isBusy: @escaping () -> Bool,
         now: @escaping () -> Date = { Date() }) {
        (self.notifier, self.defaults, self.isActive, self.isBusy) = (notifier, defaults, isActive, isBusy)
        inbox = DocumentInbox(now: now, load: { defaults.data(forKey: Self.stateKey) },
                              save: { defaults.set($0, forKey: Self.stateKey) })
        shelf = DocumentShelf(inbox: inbox, downloads: .unseen)
    }

    private var folder: Data? {
        defaults.data(forKey: Self.folderKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Watching

    var isRunning: Bool { loop != nil }

    /// The rule of the EZZK check: a launch for a portal signature does nothing on its own.
    func startIfAllowed(launchMode: AppLaunchMode, isRegularApp: Bool) {
        guard loop == nil, EZZKStatusChecker.shouldRun(launchMode: launchMode, isRegularApp: isRegularApp) else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.runOnce()
                try? await Task.sleep(for: Self.tick)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    func runOnce() async {
        shelf.connect(folder)
        if folder == nil { inbox.forget() } else { await shelf.refresh() }
        if announced, inbox.count == 0 {
            announced = false
            notifier?.clearDocumentsArrived()
        }
        // Taken before the permission is known, so that a later permission announces nothing old.
        guard let count = inbox.announcement(isActive: isActive(), isBusy: isBusy()),
              let notifier, await notifier.documentNotificationsAllowed() == true else { return }
        announced = true
        await notifier.notifyDocumentsArrived(count)
    }

    // MARK: The person

    /// Dokumenty with a connected folder are in front of the person. The only place that asks for permission, and only once.
    func documentsOpened() async {
        guard isActive(), folder != nil, let notifier else { return }
        announced = false
        notifier.clearDocumentsArrived()
        guard !isBusy(), !isAsking, !defaults.bool(forKey: Self.askedKey),
              await notifier.documentNotificationsAllowed() == nil, !isAsking else { return }
        defaults.set(true, forKey: Self.askedKey)
        isAsking = true
        await notifier.askForDocumentNotifications()
        isAsking = false
    }

    func requestOpen() {
        openRequested = true
        openRequests += 1
    }

    func takeOpenRequest() -> Bool {
        defer { openRequested = false }
        return openRequested
    }
}
