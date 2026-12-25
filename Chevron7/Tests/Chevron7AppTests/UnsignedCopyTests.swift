// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Chevron7TestSupport
import Foundation
import XCTest
@testable import Chevron7App

/// "Uložiť bez podpisu do Dokumentov" for the document open for signing. Temporary folders only.
@MainActor
final class UnsignedCopyTests: XCTestCase {
    private let pdf = TestPDFBuilderApp.typicalContractPDF()
    private var folder: URL!
    private var grant: Data!

    override func setUp() async throws {
        folder = makeTemporaryDirectory("documents")
        grant = try PhoneOutputFolder.bookmark(folder)
    }

    private func store(opening name: String = "Zmluva.pdf", in directory: URL? = nil,
                       _ bytes: Data? = nil) async throws -> SigningSessionStore {
        let settings = makeSettingsStore()
        let store = SigningSessionStore(
            signingProvider: DemoSigningProvider(), settingsStore: settings,
            recentDocumentStore: RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults()))
        let file = (directory ?? makeTemporaryDirectory("source")).appendingPathComponent(name)
        try (bytes ?? pdf).write(to: file)
        await store.loadDocument(at: file)
        XCTAssertEqual(store.step, .prepare, name)
        return store
    }

    func testKeepsTheNameNeverOverwritesAndLeavesTheDocumentOpen() async throws {
        let store = try await store(), generation = store.documentGeneration
        try Data("%PDF-1.7 another".utf8).write(to: folder.appendingPathComponent("Zmluva.pdf"))
        XCTAssertTrue(store.canSaveUnsigned(to: grant))
        let saved = try await store.saveUnsigned(to: grant)
        XCTAssertEqual(saved, "Zmluva 2.pdf")
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(saved)), pdf)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
        XCTAssertEqual(store.step, .prepare)
        XCTAssertEqual(store.documentGeneration, generation)
        XCTAssertNil(store.signedOutputURL)
        XCTAssertNil(store.lastError)
    }

    func testIsNotOfferedWhereItMakesNoSense() async throws {
        let inside = try await store(in: folder)
        XCTAssertFalse(inside.canSaveUnsigned(to: grant), "it came from Dokumenty")
        let signed = try await store(opening: "Podpis.pdf", pdf + Data("\n/Type /Sig /ByteRange [0 1 2 3]".utf8))
        XCTAssertEqual(signed.sourceSignatureKind, .signedPDF)
        XCTAssertFalse(signed.canSaveUnsigned(to: grant), "it has a signature")
        let open = try await store()
        XCTAssertFalse(open.canSaveUnsigned(to: Data()), "no folder")
        open.isSigning = true
        XCTAssertFalse(open.canSaveUnsigned(to: grant), "a signature is being made")
        open.isSigning = false
        open.reset()
        XCTAssertFalse(open.canSaveUnsigned(to: grant), "nothing is open")
    }

    func testAFileChangedSinceItWasOpenedIsNotSaved() async throws {
        let store = try await store()
        try Data("%PDF-1.7 changed".utf8).write(to: XCTUnwrap(store.sourceURL))
        do {
            _ = try await store.saveUnsigned(to: grant)
            XCTFail("saved something the person has not seen")
        } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testAScanSavedIntoTheFolderThroughAPanelIsTheirOwn() async throws {
        let inbox = DocumentInbox(load: { nil }, save: { _ in }), shelf = DocumentShelf(inbox: inbox)
        shelf.connect(grant)
        await shelf.refresh()
        let file = folder.appendingPathComponent("Sken.pdf")
        let saver = ScanSaver(choose: { _, _ in file }, discards: { true }, report: { XCTFail($0) })
        _ = await saver.save(pdf, named: "Sken.pdf")
        await shelf.refresh()
        XCTAssertEqual(shelf.items?.count, 1)
        XCTAssertEqual(inbox.count, 0)
    }
}
