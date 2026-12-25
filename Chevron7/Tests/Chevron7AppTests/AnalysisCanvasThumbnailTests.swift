// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7TestSupport
import PDFKit
import SwiftUI
import XCTest
@testable import Chevron7App

@MainActor
final class AnalysisCanvasThumbnailTests: XCTestCase {
    private final class CountingDocument: PDFDocument {
        var requested = Set<Int>()

        override func page(at index: Int) -> PDFPage? {
            requested.insert(index)
            return super.page(at: index)
        }
    }

    func testShortDocumentShowsAllThumbnails() throws {
        try withCanvas(pages: 8) { _, document, _ in
            XCTAssertEqual(document.requested, Set(0..<8))
        }
    }

    func testOpeningAndSelectingAPageDoNotReadTheWholeDocument() throws {
        let pages = 128
        try withCanvas(pages: pages) { store, document, host in
            XCTAssertTrue(document.requested.contains(1), "The strip should read more than just the current page.")
            store.previewPageIndex = 1
            host.layoutSubtreeIfNeeded()
            // Allow SwiftUI to prefetch nearby rows without tying the test to a specific OS or display scale.
            XCTAssertLessThan(document.requested.count, pages / 2)
        }
    }

    func testScrollingToLastThumbnailAndBackKeepsSelectionAndSkipsMiddlePages() throws {
        let pages = 256
        try withCanvas(pages: pages) { store, document, host in
            func scrollViews(in view: NSView) -> [NSScrollView] {
                ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
            }
            let strip = try XCTUnwrap(scrollViews(in: host).first {
                ($0.documentView?.bounds.height ?? 0) > host.bounds.height * 4
            })
            let content = try XCTUnwrap(strip.documentView)
            func scroll(to y: CGFloat) {
                strip.contentView.scroll(to: NSPoint(x: 0, y: y))
                strip.reflectScrolledClipView(strip.contentView)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                host.layoutSubtreeIfNeeded()
            }

            XCTAssertFalse(document.requested.contains(pages - 1))
            scroll(to: content.bounds.maxY - strip.contentView.bounds.height)
            XCTAssertTrue(document.requested.contains(pages - 1))
            XCTAssertEqual(store.previewPageIndex, 0)
            store.previewPageIndex = pages - 1
            host.layoutSubtreeIfNeeded()
            scroll(to: 0)
            XCTAssertEqual(strip.contentView.bounds.minY, 0, accuracy: 1)
            XCTAssertEqual(store.previewPageIndex, pages - 1)
            XCTAssertLessThan(document.requested.count, pages / 2)
        }
    }

    private func withCanvas(pages: Int, _ check: (ZakoSessionStore, CountingDocument, NSView) throws -> Void) throws {
        let data = TestPDFBuilderApp.build(pages: (0..<pages).map { index in
            let size = index.isMultiple(of: 3) ? CGSize(width: 842, height: 595) : CGSize(width: 595, height: 842)
            return (size, { _, _ in })
        })
        let document = try XCTUnwrap(CountingDocument(data: data))
        let store = ZakoSessionStore(settingsStore: makeSettingsStore())
        store.document = document
        store.analysis.totalPages = pages
        document.requested.removeAll()

        let view = AnalysisCanvasView(store: store)
            .defaultAppStorage(MemoryUserDefaults())
            .environment(\.settingsReadDeviceStatus, false)
            .frame(width: 1100, height: 640)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 640)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try check(store, document, host)
    }
}
