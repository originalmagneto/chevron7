// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Chevron7TestSupport
import Foundation
import XCTest
@testable import Chevron7App

/// A temporary folder, defaults in memory and an invented notification centre.
@MainActor
final class DocumentWatcherTests: XCTestCase {
    @MainActor private final class Centre: DocumentArrivalNotifying {
        /// Nil until the person decided.
        var allowed: Bool?
        var answer = true
        private(set) var questions = 0, posted: [Int] = [], clears = 0

        init(_ allowed: Bool?) { self.allowed = allowed }
        func documentNotificationsAllowed() async -> Bool? { allowed }
        func askForDocumentNotifications() async { questions += 1; allowed = answer }
        func notifyDocumentsArrived(_ count: Int) async { posted.append(count) }
        func clearDocumentsArrived() { clears += 1 }
    }

    private let defaults = MemoryUserDefaults()
    private var folder: URL!
    private var time = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var active = false
    private var busy = false

    override func setUp() async throws {
        folder = makeTemporaryDirectory("arrivals")
        defaults.set(try PhoneOutputFolder.bookmark(folder), forKey: "phoneOutput.folder")
    }

    private func watcher(_ centre: Centre) -> DocumentWatcher {
        DocumentWatcher(notifier: centre, defaults: defaults, isActive: { [unowned self] in active },
                        isBusy: { [unowned self] in busy }, now: { [unowned self] in time })
    }

    /// As another device would, past this app.
    private func arrive(_ names: String...) throws {
        for name in names {
            try Data("%PDF-1.7 \(name)".utf8).write(to: folder.appendingPathComponent(name))
        }
    }

    private func pass(_ watcher: DocumentWatcher, times: Int = 1) async {
        for _ in 0..<times {
            await watcher.runOnce()
            time += 30
        }
    }

    // MARK: The number and one notification

    func testSeveralArrivalsAreOneNotification() async throws {
        let centre = Centre(true), watcher = watcher(centre)
        try arrive("starý.pdf")
        await pass(watcher)
        try arrive("a.pdf", "b.pdf")
        await pass(watcher)
        XCTAssertEqual(watcher.inbox.count, 2)
        XCTAssertEqual(centre.posted, [])
        await pass(watcher, times: 20)
        XCTAssertEqual(centre.posted, [2])
        XCTAssertEqual(centre.questions, 0)
    }

    func testNoNotificationInFrontOfThePersonNorLater() async throws {
        let centre = Centre(true), watcher = watcher(centre)
        await pass(watcher)
        active = true
        try arrive("a.pdf")
        await pass(watcher)
        active = false
        await pass(watcher, times: 20)
        XCTAssertEqual(watcher.inbox.count, 1)
        XCTAssertEqual(centre.posted, [])
    }

    func testTheNotificationWaitsForACardOrAPortalRequest() async throws {
        let centre = Centre(true), watcher = watcher(centre)
        await pass(watcher)
        busy = true
        try arrive("a.pdf")
        await pass(watcher, times: 5)
        XCTAssertEqual(centre.posted, [])
        busy = false
        await pass(watcher, times: 20)
        XCTAssertEqual(centre.posted, [1])
    }

    func testWithoutPermissionOnlyTheNumberWorksAndNothingAsks() async throws {
        for allowed in [nil, false] {
            let centre = Centre(allowed), watcher = watcher(centre)
            await pass(watcher)
            try arrive("\(UUID().uuidString).pdf")
            await pass(watcher, times: 5)
            XCTAssertEqual(watcher.inbox.count, 1)
            centre.allowed = true
            await pass(watcher, times: 20)
            XCTAssertEqual(centre.posted, [], "an old arrival is not announced after the person allowed it")
            XCTAssertEqual(centre.questions, 0)
            watcher.inbox.forget()
        }
    }

    func testANotificationThatNoLongerHoldsGoesAway() async throws {
        let centre = Centre(true), watcher = watcher(centre)
        await pass(watcher)
        try arrive("a.pdf")
        await pass(watcher, times: 3)
        XCTAssertEqual(centre.posted, [1])
        XCTAssertEqual(centre.clears, 0)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("a.pdf"))
        await pass(watcher, times: 3)
        XCTAssertEqual(centre.clears, 1)
    }

    func testTheNumberSurvivesARelaunchAndADisconnectedFolderIsForgotten() async throws {
        var watcher = watcher(Centre(true))
        await pass(watcher)
        try arrive("a.pdf")
        await pass(watcher)
        let centre = Centre(true)
        watcher = self.watcher(centre)
        await pass(watcher, times: 5)
        XCTAssertEqual(watcher.inbox.count, 1)
        XCTAssertEqual(centre.posted, [])
        let grant = defaults.data(forKey: "phoneOutput.folder")
        defaults.set(Data(), forKey: "phoneOutput.folder")
        await pass(watcher)
        XCTAssertEqual(watcher.inbox.count, 0)
        XCTAssertNil(defaults.data(forKey: DocumentWatcher.stateKey))
        defaults.set(grant, forKey: "phoneOutput.folder")
        await pass(watcher)
        XCTAssertEqual(watcher.inbox.count, 0)
    }

    // MARK: The question

    func testAsksOnceWhenThePersonOpensConnectedDocuments() async throws {
        active = true
        let centre = Centre(nil)
        centre.answer = false
        let watcher = watcher(centre)
        await watcher.documentsOpened()
        XCTAssertEqual(centre.questions, 1)
        await watcher.documentsOpened()
        centre.allowed = nil
        await self.watcher(centre).documentsOpened()
        XCTAssertEqual(centre.questions, 1, "also after a relaunch and an answer the system has not kept")
        XCTAssertFalse(watcher.isAsking)
        XCTAssertGreaterThan(centre.clears, 0)
    }

    func testNeverAsksInOtherCases() async throws {
        let undecided = Centre(nil)
        await watcher(undecided).documentsOpened()
        XCTAssertEqual(undecided.questions, 0, "in the background")
        active = true
        busy = true
        await watcher(undecided).documentsOpened()
        XCTAssertEqual(undecided.questions, 0, "a card or a portal request")
        busy = false
        for allowed in [true, false] {
            let centre = Centre(allowed)
            await watcher(centre).documentsOpened()
            XCTAssertEqual(centre.questions, 0, "decided earlier, for example for EZZK")
        }
        defaults.set(Data(), forKey: "phoneOutput.folder")
        await watcher(undecided).documentsOpened()
        XCTAssertEqual(undecided.questions, 0, "no folder")
        XCTAssertNil(defaults.object(forKey: DocumentWatcher.askedKey))
    }

    // MARK: Launches and the click

    func testAPortalLaunchDoesNotWatch() {
        let watcher = watcher(Centre(true))
        watcher.startIfAllowed(launchMode: .webSigning, isRegularApp: false)
        XCTAssertFalse(watcher.isRunning)
        watcher.startIfAllowed(launchMode: .webSigning, isRegularApp: true)
        XCTAssertTrue(watcher.isRunning)
        watcher.stop()
        XCTAssertFalse(watcher.isRunning)
        watcher.startIfAllowed(launchMode: .normal, isRegularApp: false)
        XCTAssertTrue(watcher.isRunning)
        watcher.stop()
    }

    func testAClickAsksForDocumentsOnce() {
        let watcher = watcher(Centre(true))
        XCTAssertFalse(watcher.takeOpenRequest())
        watcher.requestOpen()
        XCTAssertEqual(watcher.openRequests, 1)
        XCTAssertTrue(watcher.takeOpenRequest())
        XCTAssertFalse(watcher.takeOpenRequest())
    }

    func testTheNotificationNamesNoFileAndIsNotTakenForAnother() {
        let texts = [1, 3, 5].map(RecordFirstNotifier.documentsArrivedText)
        XCTAssertEqual(texts.map(\.title), ["1 nový dokument na podpis", "3 nové dokumenty na podpis", "5 nových dokumentov na podpis"])
        XCTAssertEqual(texts.map(\.body), ["Nájdete ho v Dokumentoch v Chevron7.", "Nájdete ich v Dokumentoch v Chevron7.",
                                           "Nájdete ich v Dokumentoch v Chevron7."])
        let categories = [RecordFirstNotifier.documentsCategory, RecordFirstNotifier.categoryIdentifier, RecordFirstNotifier.fileSigningCategory]
        XCTAssertEqual(Set(categories).count, 3)
        XCTAssertEqual(RecordFirstNotifier.presentation(for: RecordFirstNotifier.documentsCategory), [])
        for category in categories.dropFirst() {
            XCTAssertEqual(RecordFirstNotifier.presentation(for: category), [.banner, .sound, .list])
        }
    }
}
