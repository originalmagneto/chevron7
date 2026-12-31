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
                [ "$#" = 0 ] && [ "$bytes" = "0000000300abff0000000000abffad" ]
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
            [ "$#" = 1 ] && [ "$1" = "--remote" ] && [ "$bytes" = "0000000300abff00000002c1c20000000000abffad" ]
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
        try await NearbyVerification.check(original: source, signed: result, access: access, list: Data([0xe1]), executable: helper("""
            bytes=$(/usr/bin/od -An -v -tx1 | /usr/bin/tr -d '[:space:]')
            [ "$1" = "--remote" ] && [ "$bytes" = "0000000300abff00000002c1c200000001e100abffad" ]
            """))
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

    /// Counts the downloads and answers them in order. The network is never used.
    private actor Lists {
        private(set) var asked = 0
        private var answers: [Data?]
        init(_ answers: [Data?]) { self.answers = answers }
        func next() throws -> Data {
            asked += 1
            guard let list = answers.removeFirst() else { throw URLError(.notConnectedToInternet) }
            return list
        }
    }

    /// Accepts the list 0xe2, refuses 0xe1.
    private func stampHelper(_ refusal: Int = 4) throws -> URL {
        try helper("""
            bytes=$(/usr/bin/od -An -v -tx1 | /usr/bin/tr -d '[:space:]')
            case "$1:$bytes" in
                --preflight:*|--time-evidence:e2|:0000000300abff00000001e200abffad) exit 0 ;;
                *) exit \(refusal) ;;
            esac
            """)
    }

    func testAStampThatCannotBeCheckedGetsOneFreshList() async throws {
        let good = Data([0xe2]), old = Data([0xe1])
        for (first, answers, asked, passes) in [
            (good, [], 0, true), (old, [good], 1, true), (nil, [good], 1, true), (old, [old], 1, false), (old, [nil], 1, false),
        ] as [(Data?, [Data?], Int, Bool)] {
            let lists = Lists(answers), url = try stampHelper()
            do {
                try await NearbyVerification.checkReturn(original: source, signed: result, list: first, executable: url,
                                                         load: { try await lists.next() })
                XCTAssertTrue(passes)
            } catch {
                XCTAssertFalse(passes)
                XCTAssertEqual(error as? NearbyVerification.Failure, .evidence)
            }
            let count = await lists.asked
            XCTAssertEqual(count, asked)
        }
        // Nothing but exit 4 is worth another try, and the check before signing does not know it.
        let lists = Lists([]), url = try stampHelper(1)
        do {
            try await NearbyVerification.checkReturn(original: source, signed: result, list: old, executable: url,
                                                     load: { try await lists.next() })
            XCTFail("Accepted a refused document")
        } catch { XCTAssertEqual(error as? NearbyVerification.Failure, .rejected) }
        await requireFailure(.unsupported, helper: try helper("/bin/cat > /dev/null\nexit 4"))
    }

    func testTheMacSaysWhetherItCanCheckSectigoBeforeTheDocumentLeaves() async throws {
        for (answer, reads) in [(Data([0xe2]), true), (Data([0xe1]), false), (nil, false)] as [(Data?, Bool)] {
            let lists = Lists([answer]), session = NearbySession(vault: MemoryPairStore())
            let flow = NearbySigningCoordinator(session: session, executable: try stampHelper(), load: { try await lists.next() })
            let list = try await flow.prepare(source)
            XCTAssertEqual(list, reads ? answer : nil)
            XCTAssertEqual(session.readsSectigo, reads)
            XCTAssertEqual(session.phase, .idle)
        }
    }

    func testAContainerIsCheckedByItsOwnRules() async throws {
        let url = try helper("""
            bytes=$(/usr/bin/od -An -v -tx1 | /usr/bin/tr -d '[:space:]')
            [ "$#" = 1 ] || exit 1
            case "$1:$bytes" in
                --container-check:00abff|--container:0000000300abff00000001e200abffad) exit 0 ;;
                *) exit 1 ;;
            esac
            """)
        let allowed = await NearbyVerification.refusal(of: source, executable: url)
        XCTAssertNil(allowed)
        try await NearbyVerification.check(original: source, signed: result, list: Data([0xe2]), container: true, executable: url)
        // Every status without a name of its own refuses too, but says nothing about the file.
        for (status, expected) in [(10, .other), (11, .mismatch), (12, .hidden), (1, .unchecked), (3, .unchecked), (4, .unchecked), (13, .unchecked)]
            as [(Int, NearbyVerification.Refusal)] {
            let refusing = try helper("/bin/cat > /dev/null\nexit \(status)")
            let refusal = await NearbyVerification.refusal(of: source, executable: refusing)
            XCTAssertEqual(refusal, expected)
            do {
                try await NearbyVerification.check(original: source, signed: result, container: true, executable: refusing)
                XCTFail("Accepted status \(status)")
            } catch { XCTAssertEqual(error as? NearbyVerification.Failure, status == 4 ? .evidence : .rejected) }
        }
        let missing = await NearbyVerification.refusal(of: source, executable: url.appendingPathComponent("missing"))
        XCTAssertEqual(missing, .unchecked)
        let crashed = await NearbyVerification.refusal(of: source, executable: try helper("kill -KILL $$"))
        XCTAssertEqual(crashed, .unchecked)
        let large = await NearbyVerification.refusal(of: Data(count: NearbyVerification.maximumSourceBytes + 1), executable: url)
        XCTAssertEqual(large, .other)
    }

    func testAPortalReturnIsCheckedWithItsNameAndNoRevocationList() async throws {
        let url = try helper("""
            bytes=$(/usr/bin/od -An -v -tx1 | /usr/bin/tr -d '[:space:]')
            [ "$#" = 1 ] || exit 1
            case "$1:$bytes" in
                --portal-check:00abff|--portal:00000005612e7064660000000300abff00abffad) exit 0 ;;
                *) exit 1 ;;
            esac
            """)
        try await NearbyVerification.checkPortal(source, executable: url)
        try await NearbyVerification.checkPortalReturn(source, named: "a.pdf", signed: result, executable: url)
        do {
            try await NearbyVerification.checkPortalReturn(source, named: "b.pdf", signed: result, executable: url)
            XCTFail("Accepted a refused return")
        } catch { XCTAssertEqual(error as? NearbyVerification.Failure, .portalReturn) }
        do {
            try await NearbyVerification.checkPortal(result, executable: url)
            XCTFail("Accepted a refused document")
        } catch { XCTAssertEqual(error as? NearbyVerification.Failure, .unsupported) }
    }

    func testAPortalRequestIsPreparedBeforeItLeavesAndCheckedWithThatForm() async throws {
        let url = try helper("""
            [ "$#" = 1 ] || exit 1
            if [ "$1" = --portal-prepare ]; then
                bytes=$(/usr/bin/od -An -v -tx1 | /usr/bin/tr -d '[:space:]')
                [ "$bytes" = 000000016100abff ] || exit 1
                /usr/bin/head -c 300000 /dev/zero
                exit 0
            fi
            [ "$1" = --portal-request ] && [ "$(/usr/bin/wc -c | /usr/bin/tr -d ' ')" = 300020 ]
            """)
        let form = try await NearbyVerification.preparePortal(request: source, host: "a", executable: url)
        XCTAssertEqual(form, Data(count: 300_000))
        try await NearbyVerification.checkPortalReturn(request: source, host: "a", form: form, signed: result, executable: url)
        do {
            try await NearbyVerification.checkPortalReturn(request: source, host: "a", form: Data(), signed: result, executable: url)
            XCTFail("Accepted a refused return")
        } catch { XCTAssertEqual(error as? NearbyVerification.Failure, .portalReturn) }
    }

    func testARefusedPortalRequestSaysWhy() async throws {
        for (status, failure) in [(1, NearbyVerification.Failure.portalRequest), (20, .formOffline), (21, .formMismatch), (22, .formInvalid)] {
            do {
                _ = try await NearbyVerification.preparePortal(request: source, host: "a", executable: try helper("cat >/dev/null; exit \(status)"))
                XCTFail("Accepted status \(status)")
            } catch { XCTAssertEqual(error as? NearbyVerification.Failure, failure) }
        }
    }

    /// The iPhone stamps a container only with Sectigo, so a Mac that cannot check that stamp keeps the document.
    func testAContainerLeavesOnlyWithTheListOfItsStampAuthority() async throws {
        for (exit, answer, message) in [
            (0, Data([0xe2]), nil),
            (0, Data([0xe1]), "Údaje na kontrolu časovej pečiatky sa nepodarilo načítať. Dokument nebol odoslaný. Skontrolujte internet."),
            (0, nil, "Údaje na kontrolu časovej pečiatky sa nepodarilo načítať. Dokument nebol odoslaný. Skontrolujte internet."),
            (11, Data([0xe2]), NearbyVerification.Refusal.mismatch.text),
        ] as [(Int, Data?, String?)] {
            let url = try helper("""
                bytes=$(/usr/bin/od -An -v -tx1 | /usr/bin/tr -d '[:space:]')
                case "$1:$bytes" in --container-check:*) exit \(exit) ;; --time-evidence:e2) exit 0 ;; *) exit 1 ;; esac
                """)
            let lists = Lists([answer]), session = NearbySession(vault: MemoryPairStore())
            let flow = NearbySigningCoordinator(session: session, executable: url, load: { try await lists.next() })
            do {
                let list = try await flow.prepare(source, container: true)
                XCTAssertEqual(list, answer)
                XCTAssertNil(message)
            } catch { XCTAssertEqual(error.localizedDescription, message) }
            XCTAssertFalse(session.releasedDocument)
            XCTAssertEqual(session.phase, .idle)
        }
    }

    func testCancellingDoesNotWaitForTheList() async throws {
        let session = NearbySession(vault: MemoryPairStore()), asked = expectation(description: "asked")
        let flow = NearbySigningCoordinator(session: session, executable: try stampHelper(), load: {
            asked.fulfill()
            try await Task.sleep(for: .seconds(60))
            return Data()
        })
        let signing = Task { try await flow.sign(name: "Zmluva.pdf", pdf: source) }
        await fulfillment(of: [asked], timeout: 5)
        let start = ContinuousClock.now
        flow.cancel()
        let ended = await signing.result
        XCTAssertThrowsError(try ended.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        XCTAssertFalse(session.releasedDocument)
    }

    private struct MemoryPairStore: NearbyPairStore {
        func load() throws -> Data? { nil }
        func remember(_ key: Data) throws {}
        func forget() throws {}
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
