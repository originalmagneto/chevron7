// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Chevron7WebBridge

final class WebSignBrowserTests: XCTestCase {
    func testOnlyTheChromiumHostCountsAsChrome() {
        XCTAssertEqual(WebSignBrowser(peer: .browserHost), .chrome)
        for peer in WebBridgePeer.allCases where peer != .browserHost {
            XCTAssertEqual(WebSignBrowser(peer: peer), .safari, "\(peer)")
        }
    }

    func testThePanelNamesTheBrowser() {
        XCTAssertEqual(WebSignBrowser.chrome.extensionLabel, "rozšírenie Chrome")
        XCTAssertEqual(WebSignBrowser.safari.extensionLabel, "rozšírenie Safari")
        XCTAssertEqual(WebSignBrowser.safari.symbolName, "safari")
        XCTAssertNotEqual(WebSignBrowser.chrome.symbolName, "safari")
    }

    func testBundleIdentifiersMatchWithoutCase() {
        XCTAssertTrue(WebSignBrowser.chrome.isApp(bundleIdentifier: "com.google.Chrome"))
        XCTAssertTrue(WebSignBrowser.chrome.isApp(bundleIdentifier: "com.brave.Browser"))
        XCTAssertTrue(WebSignBrowser.chrome.isApp(bundleIdentifier: "com.google.chrome.for.testing"))
        XCTAssertFalse(WebSignBrowser.chrome.isApp(bundleIdentifier: "com.apple.Safari"))
        XCTAssertTrue(WebSignBrowser.safari.isApp(bundleIdentifier: "com.apple.Safari"))
        XCTAssertFalse(WebSignBrowser.safari.isApp(bundleIdentifier: nil))
    }
}
