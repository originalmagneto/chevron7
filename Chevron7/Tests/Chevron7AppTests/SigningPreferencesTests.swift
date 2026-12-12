// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import PDFKit
import XCTest
import Chevron7TestSupport
import Chevron7Kit
@testable import Chevron7App

/// The signing window remembers the person's choices (`AppSettings.signingPreferences`)
/// and opens several dropped or chosen files as one batch (`openDocuments(at:)`).
@MainActor
final class SigningPreferencesTests: XCTestCase {
    private let qualifiedCertificate = SigningIdentityInfo(
        id: "engine-cert:1",
        label: "Mgr. Ján Advokát",
        issuerSummary: "I.CA Qualified 2 CA/RSA 02/2016",
        isQualified: true)
    private let mandateCertificate = SigningIdentityInfo(
        id: "engine-cert:2",
        label: "Mgr. Ján Advokát (mandátny)",
        issuerSummary: "I.CA Qualified 2 CA/RSA 02/2016",
        isMandateCertificate: true,
        isQualified: true)

    private func makeStore(settings: AppSettingsStore? = nil) -> SigningSessionStore {
        let settings = settings ?? makeSettingsStore()
        return SigningSessionStore(
            signingProvider: StubSigningProvider(),
            settingsStore: settings,
            recentDocumentStore: RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults()))
    }

    func testANewStoreStartsFromTheDefaults() {
        let store = makeStore()
        XCTAssertEqual(store.outputFormat, .attachedASIC)
        XCTAssertTrue(store.includeQualifiedTimestamp)
        XCTAssertFalse(store.includeVisibleSignature)
        XCTAssertFalse(store.convertToPDFA)
    }

    func testChoicesAreRememberedForTheNextSession() {
        let settings = makeSettingsStore()
        let first = makeStore(settings: settings)
        first.outputFormat = .embeddedPAdES
        first.includeQualifiedTimestamp = false
        first.includeVisibleSignature = true
        first.convertToPDFA = true

        XCTAssertEqual(settings.settings.signingPreferences, AppSettings.SigningPreferences(
            format: .pades, qualifiedTimestamp: false, visibleSignature: true, convertToPDFA: true))
        let next = makeStore(settings: settings)
        XCTAssertEqual(next.outputFormat, .embeddedPAdES)
        XCTAssertFalse(next.includeQualifiedTimestamp)
        XCTAssertTrue(next.includeVisibleSignature)
        XCTAssertTrue(next.convertToPDFA)
    }

    /// A signed PDF forces PAdES for itself; the next unsigned PDF takes the remembered
    /// ASiC-E again, and the forced format never reaches the settings.
    func testAFormatTheSourceForcesIsNotRemembered() async {
        let settings = makeSettingsStore()
        let store = makeStore(settings: settings)
        let signed = makeSignedPDF(named: "podpisany.pdf")
        let unsigned = makePDF(named: "novy.pdf")

        await store.openDocuments(at: [signed])
        XCTAssertEqual(store.outputFormat, .embeddedPAdES)
        XCTAssertEqual(settings.settings.signingPreferences.format, .asice)

        await store.openDocuments(at: [unsigned])
        XCTAssertEqual(store.outputFormat, .attachedASIC)
    }

    func testAStampSwitchedOffForTheSourceIsNotRemembered() {
        let settings = makeSettingsStore()
        let store = makeStore(settings: settings)
        store.includeVisibleSignature = true

        store.applySourceConstraint { store.includeVisibleSignature = false }

        XCTAssertFalse(store.includeVisibleSignature)
        XCTAssertTrue(settings.settings.signingPreferences.visibleSignature)
    }

    func testTheMandateCertificateIsTheDefaultWithoutAChoice() {
        let store = makeStore()
        store.applyReaderIdentities([qualifiedCertificate, mandateCertificate])
        XCTAssertEqual(store.selectedIdentityID, mandateCertificate.id)
    }

    func testAChosenCertificateIsPreferredWhenItsCardIsReadAgain() {
        let settings = makeSettingsStore()
        let first = makeStore(settings: settings)
        first.applyReaderIdentities([qualifiedCertificate, mandateCertificate])
        first.chooseIdentity(qualifiedCertificate.id)
        XCTAssertEqual(settings.settings.signingPreferences.certificateID, qualifiedCertificate.id)

        let next = makeStore(settings: settings)
        next.applyReaderIdentities([qualifiedCertificate, mandateCertificate])
        XCTAssertEqual(next.selectedIdentityID, qualifiedCertificate.id)
        // Another card without that certificate falls back to its mandate certificate.
        let other = makeStore(settings: settings)
        other.applyReaderIdentities([mandateCertificate])
        XCTAssertEqual(other.selectedIdentityID, mandateCertificate.id)
    }

    /// A default the store picks is not a choice and never replaces the remembered one.
    func testADefaultSelectionIsNotRemembered() {
        let settings = makeSettingsStore()
        let store = makeStore(settings: settings)
        store.applyReaderIdentities([qualifiedCertificate, mandateCertificate])
        XCTAssertNil(settings.settings.signingPreferences.certificateID)
    }

    func testOneFileOpensWithoutABatch() async {
        let store = makeStore()
        await store.openDocuments(at: [makePDF(named: "jeden.pdf")])
        XCTAssertEqual(store.queue.count, 1)
        XCTAssertEqual(store.step, .prepare)
        XCTAssertEqual(store.batchPhase, .idle)
        XCTAssertTrue(store.batchItems.isEmpty)
    }

    func testSeveralPDFsOpenAsABatchAndAContainerOnlyJoinsTheQueue() async throws {
        let store = makeStore()
        let first = makePDF(named: "prvy.pdf")
        let second = makePDF(named: "druhy.pdf")
        let container = try makeContainer(named: "kontajner.asice")

        await store.openDocuments(at: [first, container, second])

        XCTAssertEqual(store.queue.count, 3)
        XCTAssertEqual(Set(store.batchItems.map(\.displayName)), ["prvy.pdf", "druhy.pdf"])
        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertTrue(store.batchCanStart)
    }

    /// Right after launch nothing is placed yet: a remembered stamp switch must not block
    /// the batch, which then signs without a stamp.
    func testARememberedStampWithoutPlacementLeavesTheBatchUnstamped() async {
        let settings = makeSettingsStore()
        settings.settings.signingPreferences.visibleSignature = true
        let store = makeStore(settings: settings)
        XCTAssertTrue(store.includeVisibleSignature)

        await store.openDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")])

        XCTAssertEqual(store.batchPhase, .ready)
        XCTAssertTrue(store.batchCanStart)
        XCTAssertEqual(store.batchSettingsSnapshot?.includeVisibleSignature, false)
        XCTAssertTrue(settings.settings.signingPreferences.visibleSignature)
    }

    /// A drop of two PDFs and a container resolves every item to its own file, in order.
    func testDroppedItemsResolveToTheirFiles() async throws {
        let first = makePDF(named: "prvy.pdf")
        let second = makePDF(named: "druhy.pdf")
        let container = try makeContainer(named: "kontajner.asice")
        var resolved: [String] = []
        for url in [first, container, second] {
            let provider = try XCTUnwrap(NSItemProvider(contentsOf: url))
            let drop = try XCTUnwrap(DroppedDocument(provider: provider))
            XCTAssertTrue(drop.isFile)
            if let file = await drop.resolve() { resolved.append(file.lastPathComponent) }
        }
        XCTAssertEqual(resolved, ["prvy.pdf", "kontajner.asice", "druhy.pdf"])
    }

    func testOnePDFWithAContainerOpensThePDF() async throws {
        let store = makeStore()
        let pdf = makePDF(named: "zmluva.pdf")
        let container = try makeContainer(named: "kontajner.asice")

        await store.openDocuments(at: [pdf, container])

        XCTAssertEqual(store.queue.count, 2)
        XCTAssertTrue(store.batchItems.isEmpty)
        XCTAssertEqual(store.sourceURL?.lastPathComponent, "zmluva.pdf")
    }

    func testSeveralFilesWaitWhileABatchIsActive() async {
        let store = makeStore()
        await store.openDocuments(at: [makePDF(named: "a.pdf"), makePDF(named: "b.pdf")])
        let batch = store.batchItems.map(\.id)
        XCTAssertTrue(store.batchIsActive)

        await store.openDocuments(at: [makePDF(named: "c.pdf"), makePDF(named: "d.pdf")])

        XCTAssertEqual(store.batchItems.map(\.id), batch)
        XCTAssertEqual(store.queue.count, 2)
    }

    // MARK: - Files

    private func makeSignedPDF(named name: String) -> URL {
        let url = makePDF(named: name)
        var data = try! Data(contentsOf: url)
        data.append(Data("\n% /ByteRange [0 0 0 0]\n".utf8))
        try! data.write(to: url)
        return url
    }

    private func makeContainer(named name: String) throws -> URL {
        let pdfURL = makePDF(named: "vnutri.pdf")
        let entries = [
            ASiCEPackager.Entry(path: "mimetype", data: Data(ASiCEPackager.asicMimeType.utf8),
                                storeUncompressed: true),
            ASiCEPackager.Entry(path: "vnutri.pdf", data: try Data(contentsOf: pdfURL)),
            ASiCEPackager.Entry(path: "META-INF/manifest.xml", data: Data(ASiCEPackager.manifestXML(
                entries: [(path: "vnutri.pdf", mediaType: "application/pdf")]).utf8)),
        ]
        let url = pdfURL.deletingLastPathComponent().appendingPathComponent(name)
        try ASiCEPackager().package(files: entries).write(to: url)
        return url
    }

    private func makePDF(named name: String) -> URL {
        let folder = makeTemporaryDirectory("signing-preferences")
        let url = folder.appendingPathComponent(name)
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let document = PDFDocument()
        let page = PDFPage()
        page.setBounds(bounds, for: .mediaBox)
        page.setBounds(bounds, for: .cropBox)
        document.insert(page, at: 0)
        _ = document.write(to: url)
        return url
    }
}

/// Answers at once: the Demo provider asks the card reader and made every opened
/// document take seconds.
private struct StubSigningProvider: QualifiedSigningProviding {
    func availableIdentities() async -> [SigningIdentityInfo] {
        [SigningIdentityInfo(id: "identity", label: "Testovací certifikát", issuerSummary: "Test",
                             isQualified: true, requiresPIN: false)]
    }

    func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        throw SigningError.signingFailed("Tento test nepodpisuje.")
    }
}
