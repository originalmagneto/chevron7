// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
@testable import Chevron7Kit
import Chevron7TestSupport
import SwiftUI
import XCTest
@testable import Chevron7App

/// "Poslať" in the window toolbar and the width of the screens that got a scan button.
@MainActor
final class FileSharingTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        try await super.tearDown()
    }

    /// The main window follows the width of its content. These screens must stay below its floor beside the widest sidebar.
    func testScanButtonsDoNotWidenTheSmallestWindow() async throws {
        let room = MacOS27Layout.rootMinimumWidth - 320
        // The intake scrolls, so its row does not reach the window's minimum. Around the row are 24 points on each side.
        let intake = SigningIntakeView(store: signingStore(), openFiles: {}, isTargeted: false)
        XCTAssertLessThanOrEqual(NSHostingView(rootView: intake.sources).fittingSize.width, room - 48)
        let documents = host(try documentsView())
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertLessThanOrEqual(documents.contentMinSize.width, room)
    }

    /// Adding a scan opens nothing for signing, so it does not wait for a batch or a PIN, like "Pridať súbor…".
    func testScanCanBeAddedToDocumentsWhileSigning() async throws {
        for canOpen in [true, false] {
            let window = host(try documentsView(canOpen: canOpen))
            try await Task.sleep(for: .milliseconds(700))
            let button = try XCTUnwrap(window.contentView.flatMap(scanButton))
            XCTAssertTrue(button.isEnabled, "canOpen \(canOpen)")
        }
    }

    private func scanButton(in view: NSView) -> ContinuityCameraNSButton? {
        view as? ContinuityCameraNSButton ?? view.subviews.lazy.compactMap { self.scanButton(in: $0) }.first
    }

    // MARK: Poslať

    func testDocumentsSendOnlyAVisibleSelectedFileThatIsHere() {
        func item(_ name: String, isLocal: Bool = true) -> DocumentLibrary.Item {
            .init(name: name, url: URL(fileURLWithPath: "/tmp/\(name)"), modified: Date(), size: 1, isLocal: isLocal, isSigned: nil)
        }
        let here = item("Zmluva.pdf"), cloud = item("Dohoda.pdf", isLocal: false)
        XCTAssertEqual(DocumentsView.filesToSend([here, cloud], selected: here.name), [here.url])
        XCTAssertEqual(DocumentsView.filesToSend([here, cloud], selected: cloud.name), [], "only in iCloud")
        XCTAssertEqual(DocumentsView.filesToSend([cloud], selected: here.name), [], "hidden by the search")
        XCTAssertEqual(DocumentsView.filesToSend([here, cloud], selected: nil), [])
    }

    /// The list tracks the mouse to select rows, so it has to start the drag itself. A drag on a view inside
    /// the row mostly loses to that tracking.
    func testListHandsOutTheDraggedDocument() async throws {
        let window = host(try documentsView())
        try await Task.sleep(for: .milliseconds(700))
        let list = try XCTUnwrap(window.contentView.flatMap(outline))
        let writers = (0..<list.numberOfRows).compactMap { row in
            list.item(atRow: row).flatMap { list.dataSource?.outlineView?(list, pasteboardWriterForItem: $0) }
        }
        XCTAssertEqual(writers.count, 1, "one document, the section header stays")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.writeObjects(writers))
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(files?.map(\.lastPathComponent), ["Zmluva.pdf"])
    }

    private func outline(in view: NSView) -> NSOutlineView? {
        view as? NSOutlineView ?? view.subviews.lazy.compactMap { self.outline(in: $0) }.first
    }

    func testDocumentsSendNothingWithoutASelection() async throws {
        let window = host(try documentsView())
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(sendItems(in: window), 1)
        XCTAssertEqual(enabledSendItems(in: window), 0, "nothing is selected")
    }

    func testFinishedSignatureCanBeSent() async throws {
        let store = signingStore(), file = makeTemporaryDirectory("signed").appendingPathComponent("Zmluva_podpisane.pdf")
        try TestPDFBuilderApp.typicalContractPDF().write(to: file)
        store.step = .done
        store.signedOutputURL = file
        let window = host(SigningFlowView(store: store, openFiles: {}))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(enabledSendItems(in: window), 1)
    }

    func testBatchCanBeSentOnlyWhenFinished() async throws {
        let store = signingStore(), folder = makeTemporaryDirectory("batch")
        let source = folder.appendingPathComponent("a.pdf"), output = folder.appendingPathComponent("a_podpisane.pdf")
        store.batchItems = [.init(id: UUID(), displayName: "a.pdf", url: source, state: .signed, outputURL: output)]
        for (phase, count) in [(SigningSessionStore.BatchPhase.signing, 0), (.completed, 1), (.cancelled, 1)] {
            store.batchPhase = phase
            let window = host(SigningFlowView(store: store, openFiles: {}))
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(enabledSendItems(in: window), count, "\(phase)")
        }
    }

    /// The signed evidence record stays in the register. Only the client's file is offered.
    func testConversionSendsOnlyTheClientFile() async throws {
        let settings = makeSettingsStore(), folder = makeTemporaryDirectory("conversion")
        let store = ZakoSessionStore(settingsStore: settings, exampleBank: ExampleBank(directory: makeTemporaryDirectory("bank")))
        XCTAssertNil(store.deliveredFile)
        settings.evidenceStore.upsert(EvidenceRecord(
            id: store.currentRecordID, status: .processed, direction: .paperToElectronic, originalName: "Zmluva.pdf",
            newDocumentName: "Zmluva.pdf", evidenceNumber: "DEMO-261225-1", fingerprintSHA256Hex: "00",
            attestationXML: "<x/>", conversionTime: Date(), performingPersonName: "Mgr. Ján Testovací",
            securityElementCount: 0, totalPages: 1, totalSheets: 1, pdfFileName: "Zmluva.pdf",
            deliveredFileName: "Zmluva.asice", recordContainerPath: "records/zaznam.asice"))
        store.outputDirectory = folder
        XCTAssertEqual(store.deliveredFile, folder.appendingPathComponent("Zmluva.asice"))

        let missing = host(DoneView(store: store))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(sendItems(in: missing), 0, "a file moved away cannot be sent")
        try Data("PK".utf8).write(to: folder.appendingPathComponent("Zmluva.asice"))
        let window = host(DoneView(store: store))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(enabledSendItems(in: window), 1)
    }

    private func sendItems(in window: NSWindow) -> Int {
        window.toolbar?.items.filter { $0.label == "Poslať" }.count ?? 0
    }

    /// The overflow menu item follows the enabled state of the SwiftUI button. The toolbar item itself does not.
    private func enabledSendItems(in window: NSWindow) -> Int {
        window.toolbar?.items.filter { $0.label == "Poslať" && $0.menuFormRepresentation?.isEnabled == true }.count ?? 0
    }

    private func signingStore() -> SigningSessionStore {
        let settings = makeSettingsStore()
        return SigningSessionStore(
            signingProvider: DemoSigningProvider(), settingsStore: settings,
            recentDocumentStore: RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults()))
    }

    private func documentsView(canOpen: Bool = true) throws -> some View {
        let grant = try PhoneOutputFolder.bookmark(makeTemporaryDirectory("documents"))
        try DocumentLibrary.add(TestPDFBuilderApp.typicalContractPDF(), filename: "Zmluva.pdf", to: grant)
        let defaults = MemoryUserDefaults()
        defaults.set(grant, forKey: "phoneOutput.folder")
        return DocumentsView(canOpen: canOpen, open: { _ in }).defaultAppStorage(defaults).environment(\.scenePhase, .active)
    }

    private func host(_ view: some View) -> NSWindow {
        let controller = NSHostingController(rootView: view)
        controller.sceneBridgingOptions = .all
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1000, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1000, height: 700))
        window.orderFront(nil)
        windows.append(window)
        return window
    }
}
