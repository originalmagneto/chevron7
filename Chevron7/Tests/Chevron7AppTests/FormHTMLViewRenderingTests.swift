// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Chevron7App

/// The real preview view in a window: a form laid out like RPVS's (`html { display: table }`
/// after a strict DOCTYPE) draws, a form wider than the slot is scaled down to fit, and a link
/// to the outside is never loaded.
@MainActor
final class FormHTMLViewRenderingTests: XCTestCase {
    private static let doctype = #"<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN" "http://www.w3.org/TR/html4/strict.dtd">"#

    private func page(tableWidth: Int) -> String {
        Self.doctype + """
        <html lang="sk"><head><style>html{display:table;margin:auto}body{display:table-cell}
        td{border:2px solid #000;padding:6px}</style>
        <link rel="stylesheet" href="https://x.test/form.css"></head>
        <body><h1>OZNÁMENIE</h1><table style="width:\(tableWidth)px"><tr><td>Meno</td><td>Ján</td></tr></table>
        <img src="https://x.test/pixel.png"></body></html>
        """
    }

    func testARpvsShapedFormDrawsInThePanelSlot() async throws {
        let (webView, window) = try await host(FormHTMLView(html: page(tableWidth: 300), fitsWidth: true))
        defer { window.close() }
        let image = try await snapshot(webView)
        XCTAssertGreaterThan(darkPixelShare(image), 0.002, "the form drew nothing")
        XCTAssertEqual(webView.pageZoom, FormHTMLView.slotZoom, accuracy: 0.001)
        save(image, named: "form-preview-rpvs-shape")
    }

    func testAFormWiderThanTheSlotIsScaledToFit() async throws {
        let (webView, window) = try await host(FormHTMLView(html: page(tableWidth: 900), fitsWidth: true))
        defer { window.close() }
        try await waitUntil { webView.pageZoom < FormHTMLView.slotZoom - 0.01 }
        XCTAssertLessThan(webView.pageZoom, 0.5)
        let width = try await webView.evaluateJavaScript("document.documentElement.scrollWidth", in: nil,
                                                         contentWorld: .defaultClient) as? Double
        let visible = Double(webView.bounds.width) / webView.pageZoom
        XCTAssertLessThanOrEqual(try XCTUnwrap(width), visible + 2)
        save(try await snapshot(webView), named: "form-preview-wide")
    }

    func testTheFullSizeViewKeepsTheFormsOwnScale() async throws {
        let (webView, window) = try await host(FormHTMLView(html: page(tableWidth: 900), fitsWidth: false))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(webView.pageZoom, 1, accuracy: 0.001)
    }

    func testAFailedPageIsReported() async throws {
        let failed = expectation(description: "failure reported")
        let view = FormHTMLView(html: "<p>x</p>", fitsWidth: true, onFailure: { failed.fulfill() })
        let (webView, window) = try await host(view)
        defer { window.close() }
        // The web content process ending is one of the failures the panel falls back from.
        (webView.navigationDelegate as? FormHTMLView.Coordinator)?.webViewWebContentProcessDidTerminate(webView)
        await fulfillment(of: [failed], timeout: 2)
    }

    // MARK: - Hosting

    private func host(_ view: FormHTMLView) async throws -> (WKWebView, NSWindow) {
        let size = NSSize(width: 400, height: 460)
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        var found: WKWebView?
        try await waitUntil {
            found = Self.webView(in: hosting)
            return found?.isLoading == false && found?.url != nil
        }
        return (try XCTUnwrap(found), window)
    }

    private static func webView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let found = webView(in: subview) { return found }
        }
        return nil
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition())
    }

    private func snapshot(_ webView: WKWebView) async throws -> NSImage {
        try await Task.sleep(for: .milliseconds(300))
        return try await webView.takeSnapshot(configuration: nil)
    }

    private func darkPixelShare(_ image: NSImage) -> Double {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return 0 }
        var dark = 0
        let step = 2
        var total = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: step) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: step) {
                total += 1
                if let color = bitmap.colorAt(x: x, y: y), color.brightnessComponent < 0.3 { dark += 1 }
            }
        }
        return total == 0 ? 0 : Double(dark) / Double(total)
    }

    /// For a look at the result: CHEVRON7_FORM_PREVIEW_SNAPSHOTS names a folder.
    private func save(_ image: NSImage, named name: String) {
        guard let folder = ProcessInfo.processInfo.environment["CHEVRON7_FORM_PREVIEW_SNAPSHOTS"],
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
