// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import PDFKit
import SwiftUI
import XCTest
import Chevron7Kit
@testable import Chevron7App

/// A scan from an iPhone or iPad comes back through the Services pasteboard: a document
/// scan as a PDF, a photo as an image.
@MainActor
final class ZakoContinuityCameraTests: XCTestCase {
    private func pasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("chevron7-continuity-\(UUID().uuidString)"))
        addTeardownBlock { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        return pasteboard
    }

    private func pngData() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 160, bitsPerSample: 8, samplesPerPixel: 3,
            hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testAScannedPDFArrivesUnchanged() {
        let pdf = TestPDFBuilderApp.typicalContractPDF()
        let board = pasteboard()
        board.setData(pdf, forType: .pdf)

        XCTAssertEqual(ContinuityCameraNSButton.pdfData(from: board), pdf)
    }

    func testAPhotoBecomesAOnePagePDF() throws {
        let board = pasteboard()
        board.setData(try pngData(), forType: .png)

        let pdf = try XCTUnwrap(ContinuityCameraNSButton.pdfData(from: board))
        XCTAssertEqual(PDFDocument(data: pdf)?.pageCount, 1)
    }

    func testAnythingElseIsRefused() {
        let board = pasteboard()
        board.setString("text", forType: .string)

        XCTAssertNil(ContinuityCameraNSButton.pdfData(from: board))
    }

    func testTheButtonAnswersForScansOnly() {
        let button = ContinuityCameraNSButton(title: "Z iPhonu…", target: nil, action: nil)

        XCTAssertTrue(button.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject? === button)
        XCTAssertFalse(button.validRequestor(forSendType: .string, returnType: .pdf) as AnyObject? === button)
        XCTAssertFalse(button.validRequestor(forSendType: nil, returnType: .string) as AnyObject? === button)
    }

    func testTheButtonHandsTheScanOn() {
        let button = ContinuityCameraNSButton(title: "Z iPhonu…", target: nil, action: nil)
        var received: Data?
        button.onImport = { received = $0 }
        let pdf = TestPDFBuilderApp.typicalContractPDF()
        let board = pasteboard()
        board.setData(pdf, forType: .pdf)

        XCTAssertTrue(button.readSelection(from: board))
        XCTAssertEqual(received, pdf)
    }

    /// The button must match the SwiftUI buttons beside it.
    func testTheButtonTakesItsSizeAndTheEnabledStateFromSwiftUI() throws {
        for (size, disabled) in [(ControlSize.large, true), (.regular, false)] {
            let host = NSHostingView(rootView: HStack {
                ContinuityCameraButton(title: "Naskenovať iPhonom…") { _ in }.controlSize(size).disabled(disabled)
            })
            host.frame = NSRect(x: 0, y: 0, width: 300, height: 60)
            host.layoutSubtreeIfNeeded()
            let button = try XCTUnwrap(scanButton(in: host))
            XCTAssertEqual(button.isEnabled, !disabled)
            XCTAssertEqual(button.controlSize, size == .large ? .large : .regular)
        }
    }

    private func scanButton(in view: NSView) -> ContinuityCameraNSButton? {
        view as? ContinuityCameraNSButton ?? view.subviews.lazy.compactMap { self.scanButton(in: $0) }.first
    }

    func testAScanOpensForConversion() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zako-scan-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = ZakoSessionStore(settingsStore: makeSettingsStore(), exampleBank: ExampleBank(directory: dir))
        store.detectionPipelineFactory = { _, _ in DetectionPipeline(builtin: NoDetection()) }

        await store.importScan(pdfData: TestPDFBuilderApp.typicalContractPDF())

        XCTAssertNotNil(store.document)
        XCTAssertEqual(store.sourceURL?.lastPathComponent, "Sken z iPhonu.pdf")
        XCTAssertNil(store.lastError)
    }

    private struct NoDetection: SecurityElementsProviding {
        var providerName: String { "none" }
        func detect(in document: PDFDocument, pageAnalyses: [PageAnalysis]) async -> [SecurityElement] { [] }
    }
}
