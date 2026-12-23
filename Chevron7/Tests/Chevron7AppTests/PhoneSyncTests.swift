// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7App

final class PhoneSyncTests: XCTestCase {
    func testStaysHiddenUnlessTheBundleOptsIn() {
        XCTAssertFalse(PhoneSync.isEnabled(nil))
        XCTAssertFalse(PhoneSync.isEnabled(false))
        XCTAssertFalse(PhoneSync.isEnabled("true"))
        XCTAssertTrue(PhoneSync.isEnabled(true))
    }

    /// Only the guarded local development block may set the key, never a packaged build.
    func testBuildScriptSetsTheKeyOnlyForTheLocalPhoneBuild() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("build_app.sh"), encoding: .utf8)
        let parts = script.components(separatedBy: PhoneSync.infoKey)
        XCTAssertEqual(parts.count, 2)
        let block = try XCTUnwrap(parts.first?.components(separatedBy: "\nif [[ ").last)
        XCTAssertTrue(block.hasPrefix(#""${CHEVRON7_NEARBY:-0}" == 1 ]]; then"#))
        XCTAssertFalse(block.contains("\nfi\n"))
    }

    /// The relay, its token and the library must not reach a build that only announces the feature.
    func testBuildScriptEmbedsTheRelayOnlyForTheTrialApp() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("build_app.sh"), encoding: .utf8)
        let guarded = try XCTUnwrap(script.components(separatedBy: #"if [[ "${CHEVRON7_CLIENT_SIGNING:-0}" != 1 ]]; then"#).last?
            .components(separatedBy: "\n    fi\n").first)
        for part in ["RemoteLink/build.sh", "relay/embed.py", "libchevron7_remote.dylib", "svkeidpca.der"] {
            XCTAssertTrue(guarded.contains(part), part)
            XCTAssertEqual(script.components(separatedBy: part).count, guarded.components(separatedBy: part).count, part)
        }
        XCTAssertTrue(guarded.contains("elif [[ -f \"$PCA_ISSUER\""))
    }
}
