// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7TestSupport
import PDFKit
import SwiftUI
import XCTest
@testable import Chevron7App
@testable import Chevron7Kit

/// The row under the document, the sentence at the sign button and the sentence in the result.
@MainActor
final class VisualSignatureRowTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/dev/null")

    override func setUp() { root = makeTemporaryDirectory("mark-row") }

    private func makeStore(_ provider: any QualifiedSigningProviding = DemoSigningProvider()) -> SigningSessionStore {
        let settings = makeSettingsStore()
        return SigningSessionStore(signingProvider: provider, settingsStore: settings,
                                   recentDocumentStore: RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults()))
    }

    private func contract() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        for _ in 0..<3 {
            context.beginPDFPage(nil)
            for y in stride(from: 420, to: 760, by: 14) { context.fill(CGRect(x: 60, y: y, width: 470, height: 7)) }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private func pdf(_ name: String, note: Bool = false) throws -> URL {
        let url = root.appendingPathComponent(name)
        let document = try XCTUnwrap(PDFDocument(data: try contract()))
        if note {
            let icon = PDFAnnotation(bounds: CGRect(x: 60, y: 60, width: 24, height: 24), forType: .text, withProperties: nil)
            icon.contents = "Skrytý text"
            try XCTUnwrap(document.page(at: 0)).addAnnotation(icon)
        }
        try XCTUnwrap(document.dataRepresentation()).write(to: url)
        return url
    }

    /// As the signing view does it after a click.
    private func insert(into store: SigningSessionStore) throws -> SignaturePlacementState {
        let state = SignaturePlacementState(assetStore: SignatureAssetStore(applicationSupportRoot: root),
                                            document: store.document, defaults: MemoryUserDefaults(), cacheRoot: root)
        state.selectName()
        let placement = try XCTUnwrap(state.placement)
        let page = try XCTUnwrap(store.document?.page(at: placement.pageIndex))
        store.includeVisibleSignature = true
        store.visualMarkArtwork = state.artwork
        store.visualPlacement = placement
        store.signaturePage = placement.pageIndex
        store.signatureRect = PDFCoordinateConverter().displayedRect(
            placement.pageRect, cropBox: page.bounds(for: .cropBox), pageRotation: page.rotation)
        return state
    }

    func testTheRowFollowsWhatWillBeInThePDF() async throws {
        let store = makeStore()
        XCTAssertNil(VisualSignatureStatus(store: store, state: nil))
        await store.loadDocument(at: try pdf("zmluva.pdf"))
        let pages = try XCTUnwrap(store.document?.pageCount)
        XCTAssertEqual(VisualSignatureStatus(store: store, state: nil), .empty)
        // A remembered switch alone inserts nothing, so the row does not claim it.
        store.includeVisibleSignature = true
        XCTAssertEqual(VisualSignatureStatus(store: store, state: nil), .empty)

        let state = try insert(into: store)
        let status = try XCTUnwrap(VisualSignatureStatus(store: store, state: state))
        XCTAssertEqual(status, .inserted(page: pages, mayCoverContent: false))
        XCTAssertEqual(status.text, "Vložený na strane \(pages)")
        store.includeVisibleSignature = false
        XCTAssertEqual(VisualSignatureStatus(store: store, state: state), .empty)
    }

    func testTheRowSaysBeforeSigningThatNotesWouldBeLost() async throws {
        let store = makeStore()
        await store.loadDocument(at: try pdf("poznamka.pdf", note: true))
        let state = try insert(into: store)
        store.outputFormat = .embeddedPAdES
        XCTAssertNil(VisualSignatureStatus(store: store, state: state)?.note)
        store.outputFormat = .attachedASIC
        XCTAssertEqual(VisualSignatureStatus(store: store, state: state)?.note, VisualMarkObstacle.comments.message)
    }

    func testTheResultSaysWhatIsOnThePage() async throws {
        for (format, marked, expected) in [
            (SigningOutputFormat.attachedASIC, true, VisualMarkOutcome.page(0)), (.attachedASIC, false, .absent),
            (.embeddedPAdES, true, .demo), (.embeddedPAdES, false, .absent)] {
            let store = makeStore()
            await store.loadDocument(at: try pdf("v-\(format)-\(marked).pdf"))
            store.outputFormat = format
            store.includeVisibleSignature = false
            if marked { _ = try insert(into: store) }
            let page = store.signaturePage + 1
            await store.sign()
            XCTAssertNil(store.lastError)
            XCTAssertEqual(store.lastVisualMark, expected == .page(0) ? .page(page) : expected)
        }
    }

    func testTheReasonAtTheButton() async throws {
        let empty = NoCardProvider()
        let store = makeStore(empty)
        await store.loadDocument(at: try pdf("bez-karty.pdf"))
        await store.refreshIdentities()
        XCTAssertFalse(store.canSign)
        XCTAssertEqual(SigningReadiness(store: store, missingDriver: nil),
                       .waiting("Vložte občiansky preukaz alebo kartu do čítačky."))
        XCTAssertEqual(SigningReadiness(store: store, missingDriver: .init(label: "", detail: "", drivers: [.eIDKlient])),
                       .waiting("Karte v čítačke chýba ovládač eID klient."))
        store.lastError = "Časová pečiatka sa nepodarila."
        XCTAssertEqual(SigningReadiness(store: store, missingDriver: nil), .failed("Časová pečiatka sa nepodarila."))

        let ready = makeStore()
        await ready.loadDocument(at: try pdf("demo.pdf"))
        await ready.refreshIdentities()
        XCTAssertTrue(ready.canSign)
        XCTAssertNil(SigningReadiness(store: ready, missingDriver: nil))
    }

    func testTheHintIsOnlyForSomebodyWhoCanUseIt() async throws {
        let store = makeStore()
        await store.loadDocument(at: try pdf("prvy.pdf"))
        XCTAssertTrue(VisualSignatureHint.isDue(seen: false, status: .empty, store: store))
        XCTAssertFalse(VisualSignatureHint.isDue(seen: true, status: .empty, store: store))
        XCTAssertFalse(VisualSignatureHint.isDue(seen: false, status: .unavailable, store: store))
        XCTAssertFalse(VisualSignatureHint.isDue(seen: false, status: nil, store: store))
        store.isAskingForSigningPIN = true
        XCTAssertFalse(VisualSignatureHint.isDue(seen: false, status: .empty, store: store))
    }

    func testPageCountInTheWindowSubtitle() {
        XCTAssertEqual([1, 2, 4, 5, 22].map(RootView.pageCount), ["1 strana", "2 strany", "4 strany", "5 strán", "22 strán"])
    }

    func testRender() async throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render the row.")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("mark", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let store = makeStore()
        await store.loadDocument(at: try pdf("snimka.pdf"))
        let state = try insert(into: store)
        var ink = SignatureInk()
        ink.begin(at: CGPoint(x: 90, y: 120))
        for step in 1...60 {
            ink.move(to: CGPoint(x: 90 + Double(step) * 5, y: 110 + sin(Double(step) / 3) * 45 * (1 - Double(step) / 90)))
        }
        let drawn = try XCTUnwrap(ink.image())
        try state.add(drawn)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:]))
        let draft = try SignatureArtworkDraft(data: png)
        let statuses: [(String, VisualSignatureStatus)] = [
            ("empty", .empty), ("inserted", .inserted(page: 3, mayCoverContent: false)),
            ("covers", .inserted(page: 3, mayCoverContent: true)),
            ("notes", .inserted(page: 3, mayCoverContent: false, warning: VisualMarkObstacle.comments.message)),
            ("signed", .unavailable)]
        for dark in [true, false] {
            for width in [420, 700] {
                let rows = VStack(spacing: 10) {
                    VisualSignatureHint {}
                    ForEach(statuses, id: \.0) { VisualSignatureRow(status: $0.1, insert: {}, remove: {}) { EmptyView() } }
                    SigningReadinessLabel(readiness: .waiting("Vložte občiansky preukaz alebo kartu do čítačky."))
                    SigningReadinessLabel(readiness: .failed(String(repeating: "Časová pečiatka sa nepodarila, skontrolujte internet. ", count: 4)))
                    Spacer()
                }
                .padding(14).chevronWorkspace()
                try captureAppScreen(rows, named: "rows-\(width)", dark: dark, size: NSSize(width: CGFloat(width), height: 620), in: output)
            }
            for (name, step) in [("choice", VisualSignatureSheet.Step.choice), ("drawing", .drawing), ("review", .review(draft))] {
                try captureAppScreen(VisualSignatureSheet(state: state, inserted: {}, offersPhone: true, step: step)
                    .defaultAppStorage(MemoryUserDefaults()),
                                     named: "sheet-\(name)", dark: dark, size: NSSize(width: 520, height: 500), in: output)
            }
            try captureAppScreen(VisualSignatureEditor(state: state) {}, named: "editor", dark: dark,
                                 size: NSSize(width: 380, height: 380), in: output)
        }
    }
}

private struct NoCardProvider: QualifiedSigningProviding {
    func availableIdentities() async -> [SigningIdentityInfo] { [] }
    func conversionEvidence(for fileURL: URL) async throws -> ConversionEvidence { throw SigningError.identityUnavailable }
    func sign(_ request: SigningRequest) async throws -> SignedConversionResult { throw SigningError.identityUnavailable }
}
