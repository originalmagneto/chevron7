// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import Chevron7TestSupport
import SwiftUI
import XCTest
@testable import Chevron7App

/// The whole Settings view in a window that is never shown, on in-memory preferences.
@MainActor
final class SettingsNavigationTests: XCTestCase {
    func testStoredPaneOfAnEarlierVersionOpensAndIsStoredUnderItsNewKey() throws {
        let defaults = MemoryUserDefaults()
        defaults.set("ezzk", forKey: "settings.selectedPane")
        try open(defaults: defaults) { _ in
            XCTAssertEqual(defaults.string(forKey: "settings.selectedPane"), "conversion")
        }
    }

    func testLinkToARowUnderDetailsOpensThemAndScrollsThere() throws {
        let defaults = MemoryUserDefaults()
        defaults.set("general", forKey: "settings.selectedPane")
        try open(defaults: defaults) { window in
            XCTAssertEqual(self.furthestScroll(in: window), 0, accuracy: 60)
            SettingsRoute.shared.requested = SettingsTarget(section: .detectionModel)
            self.settle()
            XCTAssertEqual(defaults.string(forKey: "settings.selectedPane"), "conversion")
            XCTAssertNil(SettingsRoute.shared.requested)
            // Everything above the last section is far taller than the window.
            XCTAssertGreaterThan(self.furthestScroll(in: window), 500)
        }
    }

    func testReturnInTheSearchFieldOpensTheFirstResult() throws {
        let defaults = MemoryUserDefaults()
        try open(defaults: defaults) { window in
            let field = try XCTUnwrap(self.views(NSSearchField.self, in: window).first)
            XCTAssertGreaterThanOrEqual(field.frame.width, 180, "The sidebar must not cut the names of its places.")
            window.makeFirstResponder(field)
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.insertText("prompt", replacementRange: NSRange(location: 0, length: 0))
            self.settle()
            XCTAssertEqual(defaults.string(forKey: "settings.selectedPane"), "signing", "Typing alone opens nothing.")
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36)))
            self.settle()
            XCTAssertEqual(defaults.string(forKey: "settings.selectedPane"), "conversion")
            XCTAssertGreaterThan(self.furthestScroll(in: window), 500)
        }
    }

    private func open(defaults: UserDefaults, _ body: (NSWindow) throws -> Void) throws {
        SettingsRoute.shared.requested = nil
        let store = makeSettingsStore()
        let view = SettingsView(settingsStore: store)
            .environment(store.ezzkAccountController)
            .environment(\.settingsReadDeviceStatus, false)
            .defaultAppStorage(defaults)
            .frame(width: 900, height: 600)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        defer {
            window.contentView = nil
            window.close()
        }
        settle()
        try body(window)
    }

    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(1))
    }

    private func furthestScroll(in window: NSWindow) -> CGFloat {
        views(NSScrollView.self, in: window).map(\.contentView.bounds.origin.y).max() ?? 0
    }

    private func views<Found: NSView>(_ type: Found.Type, in window: NSWindow) -> [Found] {
        func descend(_ view: NSView) -> [Found] {
            ((view as? Found).map { [$0] } ?? []) + view.subviews.flatMap(descend)
        }
        // The search field may sit beside the content view, in the window frame.
        return (window.contentView?.superview ?? window.contentView).map(descend) ?? []
    }
}
