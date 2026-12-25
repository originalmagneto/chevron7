// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import Chevron7TestSupport
import SwiftUI
import XCTest
@testable import Chevron7App

/// A scan from the iPhone is the only copy until it is saved. No panel or alert opens here.
@MainActor
final class ScanSaverTests: XCTestCase {
    private let pdf = TestPDFBuilderApp.typicalContractPDF()

    /// Scripted answers of the person, in order. A missing answer ends the test instead of looping.
    @MainActor private final class Person {
        var files: [URL?], discards: [Bool], names: [String] = [], prompts: [String] = [], messages: [String] = []
        init(files: [URL?] = [], discards: [Bool] = []) { (self.files, self.discards) = (files, discards) }

        var saver: ScanSaver {
            ScanSaver(choose: { name, prompt in
                self.names.append(name)
                self.prompts.append(prompt)
                guard !self.files.isEmpty else { XCTFail("unexpected save panel"); return nil }
                return self.files.removeFirst()
            }, discards: {
                guard !self.discards.isEmpty else { XCTFail("unexpected question"); return true }
                return self.discards.removeFirst()
            }, report: { self.messages.append($0) })
        }
    }

    func testNameSaysWhenTheScanWasMade() throws {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute) = (2026, 12, 25, 14, 5)
        let date = try XCTUnwrap(Calendar.current.date(from: parts))
        XCTAssertEqual(ScanSaver.name(date), "Sken 25. 12. 2026 14.05.pdf")
    }

    func testSavesTheScanWhereThePersonChose() async throws {
        let file = makeTemporaryDirectory("scan").appendingPathComponent("Sken.pdf")
        let person = Person(files: [file])
        let saved = await person.saver.save(pdf, named: "Sken 1.pdf")
        XCTAssertEqual(saved, file)
        XCTAssertEqual(try Data(contentsOf: file), pdf)
        XCTAssertEqual(person.names, ["Sken 1.pdf"])
        XCTAssertEqual(person.prompts, ["Vyberte, kam sa sken uloží."])
    }

    func testCancelAsksBeforeTheScanIsLost() async throws {
        let file = makeTemporaryDirectory("scan").appendingPathComponent("Sken.pdf")
        let person = Person(files: [nil, file], discards: [false])
        let saved = await person.saver.save(pdf, named: "Sken 1.pdf")
        XCTAssertEqual(saved, file)
        XCTAssertEqual(person.names.count, 2)
        XCTAssertTrue(person.discards.isEmpty)

        let refusing = Person(files: [nil], discards: [true])
        let discarded = await refusing.saver.save(pdf, named: "Sken 1.pdf")
        XCTAssertNil(discarded)
    }

    func testFailedWriteIsShownAndThePanelComesBack() async throws {
        let folder = makeTemporaryDirectory("scan")
        let file = folder.appendingPathComponent("Sken.pdf")
        let person = Person(files: [folder.appendingPathComponent("chýba/Sken.pdf"), file])
        let saved = await person.saver.save(pdf, named: "Sken 1.pdf")
        XCTAssertEqual(saved, file)
        XCTAssertEqual(person.messages.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Sken.pdf"])
    }

    // MARK: Podpisovanie

    func testSavedScanOpensForSigningFromItsOwnFolder() async throws {
        let folder = makeTemporaryDirectory("scan")
        let file = folder.appendingPathComponent("Zmluva.pdf"), store = signingStore()
        await store.importScan(pdfData: pdf, saver: Person(files: [file]).saver)
        XCTAssertEqual(store.step, .prepare)
        XCTAssertEqual(store.sourceURL, file)
        XCTAssertEqual(store.outputDirectory(for: file), folder)
        XCTAssertNil(store.lastError)
    }

    func testDiscardedScanOpensNothing() async {
        let store = signingStore()
        await store.importScan(pdfData: pdf, saver: Person(files: [nil], discards: [true]).saver)
        XCTAssertEqual(store.step, .intake)
        XCTAssertTrue(store.queue.isEmpty)
    }

    /// Signing may start while the panel is open, for example from another window.
    func testScanSavedWhileSigningStaysOnDisk() async throws {
        let file = makeTemporaryDirectory("scan").appendingPathComponent("Sken.pdf"), store = signingStore()
        store.isSigning = true
        await store.importScan(pdfData: pdf, saver: Person(files: [file]).saver)
        XCTAssertEqual(try Data(contentsOf: file), pdf)
        XCTAssertTrue(store.queue.isEmpty)
        XCTAssertNotNil(store.lastError)
    }

    private func signingStore() -> SigningSessionStore {
        let settings = makeSettingsStore()
        return SigningSessionStore(
            signingProvider: DemoSigningProvider(), settingsStore: settings,
            recentDocumentStore: RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults()))
    }

    // MARK: Dokumenty

    func testScanGoesStraightToTheSharedFolder() async throws {
        let folder = makeTemporaryDirectory("documents"), temporary = makeTemporaryDirectory("staging")
        let shelf = DocumentShelf(), grant = try PhoneOutputFolder.bookmark(folder)
        let following = Task { await shelf.follow(grant) }
        defer { following.cancel() }
        for _ in 0..<50 where shelf.items == nil { try await Task.sleep(for: .milliseconds(50)) }
        let person = Person()
        await shelf.addScan(pdf, named: "Sken 25. 12. 2026 14.05.pdf", temporaryDirectory: temporary, saver: person.saver)
        XCTAssertEqual(shelf.items?.map(\.name), ["Sken 25. 12. 2026 14.05.pdf"])
        XCTAssertEqual(shelf.items?.first?.isSigned, false)
        XCTAssertTrue(person.names.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temporary.path), [])
    }

    /// Without a connected folder adding fails and says nothing, as it does while another change runs.
    func testScanThatCannotBeAddedIsOfferedForSaving() async throws {
        let temporary = makeTemporaryDirectory("staging")
        let file = makeTemporaryDirectory("scan").appendingPathComponent("Sken.pdf")
        let person = Person(files: [file])
        await DocumentShelf().addScan(pdf, named: "Sken 1.pdf", temporaryDirectory: temporary, saver: person.saver)
        XCTAssertEqual(person.names, ["Sken 1.pdf"])
        XCTAssertEqual(person.prompts, ["Sken sa nepodarilo pridať do Dokumentov. Vyberte, kam sa uloží."])
        XCTAssertEqual(try Data(contentsOf: file), pdf)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temporary.path), [])

        let refusing = Person(files: [nil], discards: [true])
        await DocumentShelf().addScan(pdf, named: "Sken 1.pdf", temporaryDirectory: temporary, saver: refusing.saver)
        XCTAssertEqual(refusing.names.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temporary.path), [])
    }
}
