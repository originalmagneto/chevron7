// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class TokenIdentityScannerTests: XCTestCase {
    func testScanAllDoesNotHang() {
        let finished = expectation(description: "scanAll")
        DispatchQueue.global().async {
            _ = KeychainIdentityScanner.scanAll()
            finished.fulfill()
        }
        wait(for: [finished], timeout: 8)
    }

    func testConnectedTokenIDsExcludeApple() {
        for tokenID in KeychainIdentityScanner.connectedTokenIDs() {
            let lowered = tokenID.lowercased()
            XCTAssertFalse(lowered.hasPrefix("apple."))
            XCTAssertFalse(lowered.hasPrefix("com.apple"))
        }
    }
}

final class PKCS11DiscoveryTests: XCTestCase {
    func testOnlyICATokensPreferSecureStoreWithoutProbingEID() {
        let paths = PKCS11Module.discoveryPaths(tokenIDs: ["cz.ica.securestore.ICATokenApp.ICAToken:test"])
        XCTAssertEqual(paths.first, CardDriver.icaSecureStore.libraryPath)
        XCTAssertFalse(paths.contains(CardDriver.eIDKlient.libraryPath))
    }

    func testMixedOrUnknownTokenIDsKeepDefaultDriverOrder() {
        let ica = "cz.ica.securestore.ICATokenApp.ICAToken:test"
        let eid = "sk.eid.CTKApp.CTK:test"
        XCTAssertFalse(PKCS11Module.candidatePaths.contains(CardDriver.icaSecureStore.libraryPath))
        for tokens in [[], [eid], [ica, eid], ["other:token"], [ica, "other:token"]] {
            XCTAssertEqual(PKCS11Module.discoveryPaths(tokenIDs: tokens), PKCS11Module.candidatePaths)
        }
    }

    private func list(_ script: String, timeout: TimeInterval) throws -> PKCS11BridgeClient.Response {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let helper = directory.appendingPathComponent("helper")
        try Data("#!/bin/sh\nIFS= read -r request\n\(script)\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let request = PKCS11BridgeClient.Request(cmd: "list")
        return try PKCS11BridgeClient.run(request: request, timeout: timeout, helper: helper)
    }

    func testEmptyExitDoesNotWaitForDeadline() {
        let start = ContinuousClock.now
        XCTAssertThrowsError(try list("exit 1", timeout: 5)) { error in
            guard case PKCS11BridgeError.helperFailed = error else { return XCTFail("Expected EOF, got \(error)") }
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
    }

    func testSilentDriverCannotBlockDiscoveryPastDeadline() {
        let start = ContinuousClock.now
        XCTAssertThrowsError(try list("trap '' TERM\nexec /bin/sleep 5", timeout: 0.3)) { error in
            guard case PKCS11BridgeError.timedOut = error else { return XCTFail("Expected timeout, got \(error)") }
        }
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(200))
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
    }

    func testDiscoveryReadsSplitReplyWithoutWaitingForDriverShutdown() throws {
        let start = ContinuousClock.now
        let result = try list(#"""
            /usr/bin/head -c 262144 /dev/zero >&2
            printf '{"ok":'
            /bin/sleep 0.05
            printf 'true,"certs":[]}\n'
            exec /bin/sleep 5
            """#, timeout: 4)
        XCTAssertEqual(result.certs?.count, 0)
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
    }
}
