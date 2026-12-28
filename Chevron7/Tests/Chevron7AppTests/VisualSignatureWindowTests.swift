// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7TestSupport
import PDFKit
import SwiftUI
import XCTest
@testable import Chevron7App
@testable import Chevron7Kit

/// The signing screen in a window, driven through the store the way its buttons do.
@MainActor
final class VisualSignatureWindowTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/dev/null")
    private var defaults = MemoryUserDefaults()
    private var window: NSWindow?

    override func setUp() async throws {
        root = makeTemporaryDirectory("mark-window")
        defaults = MemoryUserDefaults()
    }

    override func tearDown() async throws {
        window?.contentView = nil
        window?.close()
        window = nil
    }

    private func pdf(_ name: String, lines: [Int], rotation: Int = 0) throws -> URL {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        for (index, count) in lines.enumerated() {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            for line in 0...count {
                let text = line == 0 ? "\(name), strana \(index + 1)" : "Skúšobný text medzi vymyslenými stranami, ktorý siaha takmer od okraja po okraj, riadok \(line)."
                text.draw(at: CGPoint(x: 60, y: 770 - line * 20), withAttributes: [.font: NSFont.systemFont(ofSize: line == 0 ? 18 : 11)])
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        for index in 0..<document.pageCount { document.page(at: index)?.rotation = rotation }
        let url = root.appendingPathComponent(name + ".pdf")
        XCTAssertTrue(document.write(to: url))
        return url
    }

    private func makeStore() -> SigningSessionStore {
        let settings = makeSettingsStore()
        settings.useRealSigningProvider(DemoSigningProvider())
        return SigningSessionStore(signingProvider: settings.signingProvider, settingsStore: settings,
                                   recentDocumentStore: RecentDocumentStore(settingsStore: settings, defaults: defaults))
    }

    private func show(_ store: SigningSessionStore, size: NSSize = NSSize(width: 1180, height: 760), dark: Bool = true) async throws {
        let view = SigningFlowView(store: store, openFiles: {})
            .environment(\.visualMarkStorage, VisualMarkStorage(root: root, cacheRoot: root, defaults: defaults))
            .environment(\.settingsReadDeviceStatus, false)
            .defaultAppStorage(defaults)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        window.orderFront(nil)
        self.window = window
        try await settle()
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(500))
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func capture(_ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"], let host = window?.contentView else { return }
        let folder = URL(fileURLWithPath: path).appendingPathComponent("window", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        window?.effectiveAppearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: bitmap) }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
    }

    private func saveSignature() throws {
        var ink = SignatureInk()
        ink.begin(at: CGPoint(x: 90, y: 120))
        for step in 1...60 {
            ink.move(to: CGPoint(x: 90 + Double(step) * 5, y: 110 + sin(Double(step) / 3) * 45 * (1 - Double(step) / 90)))
        }
        _ = try SignatureAssetStore(applicationSupportRoot: root).add(XCTUnwrap(ink.image()))
    }

    private func row(_ store: SigningSessionStore) -> VisualSignatureStatus? {
        VisualSignatureStatus(store: store, state: store.currentVisualMark)
    }

    func testInsertChangeOfDocumentAndRemove() async throws {
        try saveSignature()
        let store = makeStore()
        await store.addDocuments(at: [try pdf("Zmluva A", lines: [30, 30, 12]), try pdf("Zmluva B", lines: [8])], selectLast: false)
        await store.selectQueueItem(try XCTUnwrap(store.queue.first?.id))
        await store.refreshIdentities()
        store.outputFormat = .attachedASIC
        try await show(store)
        XCTAssertEqual(row(store), .empty)
        XCTAssertFalse(defaults.bool(forKey: VisualSignatureHint.seenKey))
        try capture("1-prazdny")

        XCTAssertTrue(store.insertVisualMark())
        try await settle()
        XCTAssertEqual(row(store), .inserted(page: 3, mayCoverContent: false))
        // The very first insertion shows the signer, not a stand-in text.
        XCTAssertEqual(store.currentVisualMark?.cardContent?.signerName,
                       store.identities.first { $0.id == store.selectedIdentityID }?.label)
        XCTAssertTrue(defaults.bool(forKey: VisualSignatureHint.seenKey))
        try capture("2-vlozeny")

        // The other document has one page. Its mark is its own, never the place from the first.
        let before = store.visualPlacement
        await store.selectQueueItem(try XCTUnwrap(store.queue.last?.id))
        try await settle()
        XCTAssertEqual(row(store), .inserted(page: 1, mayCoverContent: false))
        XCTAssertNotEqual(store.visualPlacement?.pageRect, before?.pageRect)
        try capture("3-druhy-dokument")

        store.removeVisualMark()
        try await settle()
        XCTAssertFalse(store.takesVisualMark)
        XCTAssertEqual(row(store), .empty)
        XCTAssertEqual(try SignatureAssetStore(applicationSupportRoot: root).listAssets().count, 1)
    }

    /// The screen then opens the sheet for adding one.
    func testWithoutASavedSignatureThereIsNothingToInsert() async throws {
        let store = makeStore()
        await store.loadDocument(at: try pdf("Zmluva A", lines: [10]))
        try await show(store)
        XCTAssertFalse(store.insertVisualMark())
        XCTAssertEqual(row(store), .empty)
        XCTAssertNil(store.visualPlacement)
    }

    func testAnotherSectionOrWindowKeepsTheChosenPlace() async throws {
        try saveSignature()
        let store = makeStore()
        await store.loadDocument(at: try pdf("Zmluva A", lines: [10, 10, 10]))
        try await show(store)
        XCTAssertTrue(store.insertVisualMark())
        store.currentVisualMark?.selectPage(0)
        store.currentVisualMark?.move(right: -120, down: 30)
        try await settle()
        let chosen = try XCTUnwrap(store.visualPlacement)
        XCTAssertEqual(chosen.pageIndex, 0)
        XCTAssertFalse(store.visualPlacementIsAutomatic)

        window?.contentView = nil
        window?.close()
        try await show(store)
        XCTAssertEqual(store.visualPlacement, chosen)
        XCTAssertEqual(store.currentVisualMark?.placement, chosen)
    }

    func testAMessageGoesAwayWithTheSettingItWasAbout() async throws {
        let store = makeStore()
        await store.loadDocument(at: try pdf("Zmluva A", lines: [10]))
        store.outputFormat = .attachedASIC
        try await show(store)
        store.lastError = VisualMarkObstacle.comments.message
        try await settle()
        XCTAssertNotNil(store.lastError)
        store.outputFormat = .embeddedPAdES
        try await settle()
        XCTAssertNil(store.lastError)
    }

    /// The page analysis is slower than a click. The place must come from the page itself.
    func testTheLastPageIsMeasuredBeforeTheAnalysisEnds() async throws {
        try saveSignature()
        let store = makeStore()
        let url = try pdf("Dlha", lines: [10, 10])
        let document = try XCTUnwrap(PDFDocument(url: url))
        document.page(at: 1)?.rotation = 90
        XCTAssertTrue(document.write(to: url))
        await store.loadDocument(at: url)
        store.analysis = .empty()
        store.prepareVisualMark(VisualMarkStorage(root: root, cacheRoot: root, defaults: defaults).state)
        XCTAssertTrue(store.insertVisualMark())
        let page = try XCTUnwrap(store.document?.page(at: 1))
        XCTAssertEqual(store.signaturePage, 1)
        XCTAssertEqual(store.signatureRect, PDFCoordinateConverter().displayedRect(
            try XCTUnwrap(store.visualPlacement).pageRect, cropBox: page.bounds(for: .cropBox), pageRotation: 90))
    }

    func testNarrowLightWindowAndRotatedPage() async throws {
        try saveSignature()
        let store = makeStore()
        await store.loadDocument(at: try pdf("Otočená", lines: [10], rotation: 90))
        store.outputFormat = .attachedASIC
        try await show(store, size: NSSize(width: 760, height: 640), dark: false)
        XCTAssertTrue(store.insertVisualMark())
        try await settle()
        XCTAssertEqual(row(store), .inserted(page: 1, mayCoverContent: false))
        try capture("4-uzke-otocena")
        await store.sign()
        XCTAssertNil(store.lastError)
        try await settle()
        XCTAssertEqual(store.lastVisualMark, .page(1))
        try capture("5-vysledok")
    }

    // MARK: Batch

    private func batch(_ urls: [URL], move: Bool = false, format: SigningOutputFormat = .attachedASIC) async throws -> SigningSessionStore {
        try saveSignature()
        let store = makeStore()
        await store.loadDocument(at: urls[0])
        store.outputFormat = format
        store.includeQualifiedTimestamp = false
        store.prepareVisualMark(VisualMarkStorage(root: root, cacheRoot: root, defaults: defaults).state)
        XCTAssertTrue(store.insertVisualMark())
        if move { store.currentVisualMark?.move(right: -8); store.syncVisualMark() }
        await store.addDocuments(at: Array(urls.dropFirst()), selectLast: false)
        await store.prepareBatch(ids: store.queue.map(\.id))
        XCTAssertEqual(store.batchPhase, .ready)
        return store
    }

    func testABatchLooksForFreeSpaceInEveryDocument() async throws {
        let urls = [try pdf("Kratka", lines: [6]), try pdf("Dlhsia", lines: [22]), try pdf("Plna", lines: [37])]
        let store = try await batch(urls)
        let plans = store.batchItems.compactMap(\.stampPlan)
        XCTAssertEqual(plans.count, 3)
        XCTAssertEqual(plans[0].rect, store.signatureRect)
        let page = try XCTUnwrap(PDFDocument(url: urls[1])?.page(at: 0))
        XCTAssertFalse(BlankSpaceFinder().isFree(plans[0].rect, on: page), "the place from the first covers the second")
        XCTAssertTrue(BlankSpaceFinder().isFree(plans[1].rect, on: page))
        XCTAssertNil(store.batchItems[1].stampNote)
        XCTAssertEqual(store.batchItems[2].stampNote, "Vizuálny podpis: strana 1. Skontrolujte, či neprekrýva text.")
    }

    func testABatchKeepsAPlaceChosenByHandAndSaysWhereItCoversText() async throws {
        let store = try await batch([try pdf("Kratka", lines: [6]), try pdf("Dlhsia", lines: [22])], move: true)
        XCTAssertEqual(store.batchItems[1].stampPlan?.rect, store.signatureRect)
        XCTAssertEqual(store.batchItems[1].stampNote, "Vizuálny podpis: strana 1. Skontrolujte, či neprekrýva text.")
    }
}
