// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7App
import Chevron7Kit
import Chevron7WebBridge

final class ChromiumIntegrationTests: XCTestCase {
    private typealias Entry = ChromiumNativeHostInstaller.Entry

    private func entry(_ browser: ChromiumBrowser, _ state: Entry.State, _ folder: String = "x") -> Entry {
        Entry(browser: browser, userDataPath: folder, manifest: URL(fileURLWithPath: "/tmp/\(folder).json"), state: state)
    }

    func testSummaryFollowsTheManifestsFound() {
        XCTAssertEqual(ChromiumIntegration.Summary([]), .noBrowser)
        XCTAssertEqual(ChromiumIntegration.Summary([entry(.chrome, .missing), entry(.brave, .missing)]),
                       .notInstalled(browsers: [.chrome, .brave]))
        XCTAssertEqual(ChromiumIntegration.Summary([entry(.chrome, .installed, "a"), entry(.chrome, .installed, "b")]),
                       .installed(browsers: [.chrome]))
        XCTAssertEqual(ChromiumIntegration.Summary([entry(.chrome, .installed), entry(.edge, .missing)]),
                       .needsUpdate(browsers: [.chrome, .edge]))
        XCTAssertEqual(ChromiumIntegration.Summary([entry(.chrome, .stale(path: "/old"))]),
                       .needsUpdate(browsers: [.chrome]))
    }

    func testTextNamesTheBrowsers() {
        XCTAssertEqual(ChromiumIntegration.Summary.installed(browsers: [.chrome, .edge]).text,
                       "Prepojenie je nainštalované pre Chrome, Edge.")
        XCTAssertFalse(ChromiumIntegration.Summary.noBrowser.isInstalled)
        XCTAssertTrue(ChromiumIntegration.Summary.needsUpdate(browsers: [.brave]).isInstalled)
    }

    func testChromePillShowsOnlyOnceSetUp() {
        let off = SettingsStatus.browserFinder(agent: .enabled, quickAction: .visible,
                                               chromium: .notInstalled(browsers: [.chrome]))
        XCTAssertFalse(off.contains { $0.text.contains("Chrome") })
        let on = SettingsStatus.browserFinder(agent: .enabled, quickAction: .visible,
                                              chromium: .installed(browsers: [.chrome]))
        XCTAssertTrue(on.contains { $0.text == "Chrome prepojené" && $0.tone == .ok })
        let stale = SettingsStatus.browserFinder(agent: .enabled, quickAction: .visible,
                                                 chromium: .needsUpdate(browsers: [.chrome]))
        XCTAssertTrue(stale.contains { $0.tone == .attention && $0.text.contains("Chrome") })
    }
}
