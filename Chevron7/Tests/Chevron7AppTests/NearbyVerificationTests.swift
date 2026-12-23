// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7App
@testable import Chevron7Kit

@MainActor
final class NearbyVerificationTests: XCTestCase {
    private let source = Data([0, 0xab, 0xff])
    private let result = Data([0, 0xab, 0xff, 0xad])

    private func helper(_ script: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("verifier")
        try ("#!/bin/sh\n" + script + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private func requireFailure(_ expected: NearbyVerification.Failure, original: Data? = nil,
                                signed: Data? = nil, helper: URL, timeout: Duration = .seconds(3)) async {
        do {
            try await NearbyVerification.check(original: original ?? source, signed: signed,
                                               executable: helper, timeout: timeout)
            XCTFail("Verification unexpectedly succeeded")
        } catch {
            XCTAssertEqual(error as? NearbyVerification.Failure, expected)
            XCTAssertFalse(error.localizedDescription.contains("private-fixture"))
        }
    }

    func testPreflightAndReturnHaveDistinctExactBinaryFrames() async throws {
        let url = try helper("""
            bytes=$(/usr/bin/od -An -v -tx1 | /usr/bin/tr -d '[:space:]')
            if [ "$#" = 1 ] && [ "$1" = "--preflight" ]; then
                [ "$bytes" = "0000000300abff" ]
            else
                [ "$#" = 0 ] && [ "$bytes" = "0000000300abff00abffad" ]
            fi
            """)
        try await NearbyVerification.check(original: source, executable: url)
        try await NearbyVerification.check(original: source, signed: result, executable: url)
        await requireFailure(.rejected, signed: Data(), helper: url)
        await requireFailure(.unsupported, original: Data(), helper: url)
        await requireFailure(.unsupported, original: Data(count: 32 * 1024 * 1024 + 1), helper: url)
        await requireFailure(.rejected, signed: Data(count: 34 * 1024 * 1024 + 1), helper: url)
    }

    /// A self-signed synthetic certificate for "Jana Vzorová". Its key was thrown away.
    private let certificate = Data(base64Encoded: """
        MIIBZTCCAQqgAwIBAgIUbyPAvlVBbxQ3ljRp5uMmhdMmXv8wCgYIKoZIzj0EAwIwGDEWMBQGA1UEAwwNSmFuYSBWem9yb3bDoTAe
        Fw0yNjEyMjIxMTEzMzBaFw0zNjEyMTkxMTEzMzBaMBgxFjAUBgNVBAMMDUphbmEgVnpvcm92w6EwWTATBgcqhkjOPQIBBggqhkjO
        PQMBBwNCAAQmvUH3xYDRYZgu0zPe1bQ0vGyCiUPpxYhZFesNIw3iykbJnRzjEzy+9hrDWrO6p5pMIGeVYsuZ7uOjdzTvBRA5ozIw
        MDAdBgNVHQ4EFgQUkSuv9rpKUn2wfaFcw+3OMEZggVswDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNJADBGAiEA0W+iNaYK
        Sut+Mp4Q2g4SnYehyvoZsMxz7HraT/2dS1UCIQD0EWhOR/ZHoMN/9ZhQgg4t+GsBE8nXgy7yvpjKQIkHbA==
        """, options: .ignoreUnknownCharacters)!

    func testRemoteReturnSendsTheAccessCertificateAndNamesAnotherSigner() async throws {
        let url = try helper("""
            bytes=$(/usr/bin/od -An -v -tx1 | /usr/bin/tr -d '[:space:]')
            [ "$#" = 1 ] && [ "$1" = "--remote" ] && [ "$bytes" = "0000000300abff00000002c1c200abffad" ]
            """)
        let access = Data([0xc1, 0xc2])
        try await NearbyVerification.check(original: source, signed: result, access: access, executable: url)
        for (script, expected) in [("exit 3", NearbyVerification.Failure.otherPerson), ("exit 1", .rejected)] {
            let refusing = try helper("/bin/cat > /dev/null\n" + script)
            do {
                try await NearbyVerification.check(original: source, signed: result, access: access, executable: refusing)
                XCTFail("Accepted a refused signature")
            } catch { XCTAssertEqual(error as? NearbyVerification.Failure, expected) }
        }
        // Only the remote mode knows another person. Elsewhere 3 is an ordinary failure.
        await requireFailure(.rejected, signed: result, helper: try helper("/bin/cat > /dev/null\nexit 3"))
    }

    func testAccessProofIsSentWholeAndGivesANameOnlyWhenAccepted() async throws {
        let proof = RemoteProof(leaf: certificate, signature: Data([0xd1]))
        let leaf = certificate.map { String(format: "%02x", $0) }.joined()
        let accepting = try helper("""
            bytes=$(/usr/bin/od -An -v -tx1 | /usr/bin/tr -d '[:space:]')
            [ "$#" = 1 ] && [ "$1" = "--access" ] && [ "$bytes" = "00000001a100000002b1b200000001d1\(leaf)" ]
            """)
        let name = try await NearbyVerification.holder(message: Data([0xb1, 0xb2]), proof: proof, issuer: Data([0xa1]),
                                                       executable: accepting)
        XCTAssertEqual(name, "Jana Vzorová")
        for (helper, leaf) in [(try helper("/bin/cat > /dev/null\nexit 1"), certificate),
                               (try helper("/bin/cat > /dev/null"), Data([1]))] {
            do {
                _ = try await NearbyVerification.holder(message: Data([0xb1]), proof: RemoteProof(leaf: leaf, signature: Data([0xd1])),
                                                        issuer: Data([0xa1]), executable: helper)
                XCTFail("A refused proof or an unreadable certificate gave a name")
            } catch { XCTAssertEqual(error as? NearbyVerification.Failure, .rejected) }
        }
    }

    func testMissingHelperRejectionAndSignalFailClosed() async throws {
        let reject = try helper("echo private-fixture >&2\nexit 1")
        await requireFailure(.unavailable, helper: reject.appendingPathComponent("missing"))
        await requireFailure(.unsupported, helper: reject)
        await requireFailure(.rejected, signed: result, helper: reject)
        let signalled = try helper("kill -KILL $$")
        await requireFailure(.rejected, signed: result, helper: signalled)
    }

    func testEarlyExitEvenWithZeroStatusCannotAcceptAPartialFrameOrRaiseSIGPIPE() async throws {
        let url = try helper("exit 0")
        await requireFailure(.rejected, signed: Data(count: 4 * 1024 * 1024), helper: url)
    }

    func testTimeoutIncludesBlockedWriteAndWaitingForExit() async throws {
        let url = try helper("exec /bin/sleep 15")
        await requireFailure(.timeout, signed: Data(count: 4 * 1024 * 1024), helper: url,
                             timeout: .milliseconds(150))
        await requireFailure(.timeout, signed: result, helper: url, timeout: .milliseconds(150))
    }

    func testCancellationStopsBlockedWriter() async throws {
        let url = try helper("exec /bin/sleep 15")
        let task = Task {
            try await NearbyVerification.check(original: source, signed: Data(count: 4 * 1024 * 1024),
                                               executable: url, timeout: .seconds(3))
        }
        try await Task.sleep(for: .milliseconds(80))
        task.cancel()
        do {
            try await task.value
            XCTFail("Cancelled verification unexpectedly succeeded")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}
