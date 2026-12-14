// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Chevron7WebBridge

final class WebSignBrowserTests: XCTestCase {
    func testOnlyAConnectionFromTheChromiumHostReadsTheBrowserName() {
        XCTAssertEqual(WebSignBrowser(fromChromiumHost: false, named: "edge"), .safari)
        XCTAssertEqual(WebSignBrowser(fromChromiumHost: true, named: "edge"), .chromium(.edge))
        XCTAssertEqual(WebSignBrowser(fromChromiumHost: true, named: "brave"), .chromium(.brave))
    }

    func testAnOlderHostOrAnUnknownNameMeansChrome() {
        XCTAssertEqual(WebSignBrowser(fromChromiumHost: true, named: nil), .chromium(.chrome))
        XCTAssertEqual(WebSignBrowser(fromChromiumHost: true, named: "netscape"), .chromium(.chrome))
    }

    func testLabelsNameTheBrowser() {
        XCTAssertEqual(WebSignBrowser.safari.extensionLabel, "rozšírenie Safari")
        XCTAssertEqual(WebSignBrowser.chromium(.chrome).extensionLabel, "rozšírenie Chrome")
        XCTAssertEqual(WebSignBrowser.chromium(.edge).extensionLabel, "rozšírenie Edge")
        XCTAssertEqual(WebSignBrowser.chromium(.vivaldi).extensionLabel, "rozšírenie Vivaldi")
        XCTAssertEqual(WebSignBrowser.safari.symbolName, "safari")
        XCTAssertNotEqual(WebSignBrowser.chromium(.arc).symbolName, "safari")
    }

    func testRecognisesEachBrowsersAppsCaseInsensitively() {
        XCTAssertTrue(WebSignBrowser.safari.isApp(bundleIdentifier: "com.apple.Safari"))
        XCTAssertTrue(WebSignBrowser.chromium(.chrome).isApp(bundleIdentifier: "com.google.Chrome"))
        XCTAssertTrue(WebSignBrowser.chromium(.chrome).isApp(bundleIdentifier: "com.google.Chrome.canary"))
        XCTAssertTrue(WebSignBrowser.chromium(.edge).isApp(bundleIdentifier: "com.microsoft.edgemac"))
        XCTAssertTrue(WebSignBrowser.chromium(.chromeForTesting).isApp(bundleIdentifier: "com.google.chrome.for.testing"))
        XCTAssertFalse(WebSignBrowser.chromium(.chrome).isApp(bundleIdentifier: "com.brave.Browser"))
        XCTAssertFalse(WebSignBrowser.chromium(.chrome).isApp(bundleIdentifier: "com.apple.Safari"))
        XCTAssertFalse(WebSignBrowser.safari.isApp(bundleIdentifier: nil))
    }
}
