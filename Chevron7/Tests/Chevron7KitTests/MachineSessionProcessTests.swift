// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7Kit
import Chevron7WebBridge

/// The machine protocol v2 session runs one helper process for many requests. A request
/// the app cancelled (a validation that timed out) keeps running in the engine, which later
/// emits events for it. Those late events must not fail the other requests on the session.
final class MachineSessionProcessTests: XCTestCase {
    private var directory: URL!
    private var sessions: [MachineSessionProcess] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "MachineSessionProcessTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for session in sessions { await session.stop() }
        sessions = []
        try? FileManager.default.removeItem(at: directory)
    }

    func testLateEventsOfACancelledRequestDoNotFailAnotherRequest() async throws {
        let marker = directory.appending(path: "release")
        let configuration = try makeHelper(script: """
            IFS= read -r first
            IFS= read -r second
            while [ ! -f '\(marker.path)' ]; do /bin/sleep 0.05; done
            printf '{"protocolVersion":2,"requestId":"req-A","type":"request.started","emittedAt":"2026-10-01T10:00:00Z","payload":{}}\\n'
            printf '{"protocolVersion":2,"requestId":"req-A","type":"request.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{}}\\n'
            printf '{"protocolVersion":2,"requestId":"req-B","type":"request.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{}}\\n'
            /bin/sleep 5
            """)
        let session = makeSession()

        let cancelled = Task { try await session.send(Self.validate("req-A"), configuration: configuration) }
        let other = Task { try await session.send(Self.validate("req-B"), configuration: configuration) }
        try await session.waitForPendingRequests(2)
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("The cancelled request must not complete.")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .cancelled)
        }

        try Data().write(to: marker)
        let events = try await other.value

        XCTAssertEqual(events.map(\.type), [.requestCompleted])
        XCTAssertEqual(events.map(\.requestID), ["req-B"])
    }

    /// Also a reproducible pipe benchmark. Set CHEVRON7_BENCH_FORM=1 for five 4 MiB replies.
    /// The helper only replays a synthetic event. Time includes the pipe and protocol decoding.
    func testFragmentedFormVisualizationPreservesContentAndEventOrder() async throws {
        let benchmark = ProcessInfo.processInfo.environment["CHEVRON7_BENCH_FORM"] == "1"
        let size = benchmark ? 4 * 1024 * 1024 : 256 * 1024
        let text = String(decoding: (0..<size).map { UInt8(65 + $0 % 23) }, as: UTF8.self)
        let reply = directory.appending(path: "form.jsonl")
        let fixture = """
            {"protocolVersion":2,"requestId":"form","type":"request.started","emittedAt":"2026-10-01T10:00:00Z","payload":{}}
            {"protocolVersion":2,"requestId":"form","type":"visualization.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{"kind":"TXT","bytes":\(size),"content":"\(text)"}}
            {"protocolVersion":2,"requestId":"form","type":"request.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{}}

            """
        try Data(fixture.utf8).write(to: reply)
        let configuration = try makeHelper(script: """
            while IFS= read -r line; do
              /bin/dd if='\(reply.path)' bs=16384 2>/dev/null
            done
            """)
        let session = makeSession()
        let request = MachineV2Request(protocolVersion: 2, requestID: "form", operation: .visualize,
                                       payload: ["source": .string("form.xml"), "eform": .object([:])])
        for _ in 0..<(benchmark ? 5 : 1) {
            let start = ContinuousClock.now
            let events = try await session.send(request, configuration: configuration)
            XCTAssertEqual(events.map(\.type), [.requestStarted, .visualizationCompleted, .requestCompleted])
            let preview = try FormVisualization.decode(payload: XCTUnwrap(events.first { $0.type == .visualizationCompleted }).payload)
            if benchmark { print("Visualization \(size) bytes in \(ContinuousClock.now - start)") }
            XCTAssertTrue(preview == .text(text), "The pipe must preserve every byte in order")
        }
    }

    func testTruncatedLineFailsAndDoesNotContaminateTheNextHelper() async throws {
        let marker = directory.appending(path: "started")
        let configuration = try makeHelper(script: """
            IFS= read -r request
            if [ ! -f '\(marker.path)' ]; then
              : > '\(marker.path)'
              printf '{"protocolVersion":2,"requestId":"req-A"'
              exit 7
            fi
            printf '{"protocolVersion":2,"requestId":"req-B","type":"request.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{}}\\n'
            exit 0
            """)
        let session = makeSession()
        do {
            _ = try await session.send(Self.validate("req-A"), configuration: configuration)
            XCTFail("An incomplete event must fail on exit")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .helperExited(status: 7))
        }

        // The helper exits immediately after writing. Its complete terminal event still counts.
        let events = try await session.send(Self.validate("req-B"), configuration: configuration)
        XCTAssertEqual(events.map(\.type), [.requestCompleted])
        XCTAssertEqual(events.map(\.requestID), ["req-B"])
    }

    func testExitWithInheritedStdoutDoesNotWaitForTheDescendant() async throws {
        for status in [0, 7] {
            let configuration = try makeHelper(script: """
                IFS= read -r request
                /bin/sleep 4 &
                printf '{"protocolVersion":2,'
                exit \(status)
                """)
            let session = makeSession()
            let start = ContinuousClock.now
            do {
                _ = try await session.send(Self.validate("partial"), configuration: configuration)
                XCTFail("An incomplete reply must fail even when the helper exits cleanly")
            } catch let failure as MachineSessionProcessFailure {
                XCTAssertEqual(failure, .helperExited(status: Int32(status)))
            }
            XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        }
    }

    func testClosedInputFailsTheNextRequestWithoutReplayingIt() async throws {
        let configuration = try makeHelper(script: """
            IFS= read -r first
            exec 0<&-
            printf '{"protocolVersion":2,"requestId":"req-A","type":"request.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{}}\\n'
            exec /bin/sleep 4
            """)
        let session = makeSession()
        let events = try await session.send(Self.validate("req-A"), configuration: configuration)
        XCTAssertEqual(events.map(\.type), [.requestCompleted])
        do {
            _ = try await session.send(Self.validate("req-B"), configuration: configuration)
            XCTFail("The helper closed its input before this request")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .requestFailed(code: "HELPER_INPUT_CLOSED"))
        }
    }

    func testStopDuringAnIncompleteEventCancelsThePendingRequest() async throws {
        let marker = directory.appending(path: "partial")
        let configuration = try makeHelper(script: """
            IFS= read -r request
            printf '{"protocolVersion":2,'
            : > '\(marker.path)'
            IFS= read -r next
            """)
        let session = makeSession()
        let pending = Task { try await session.send(Self.validate("partial"), configuration: configuration) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: marker.path) {
            guard ContinuousClock.now < deadline else {
                pending.cancel()
                return XCTFail("The helper never started its reply")
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        await session.stop()
        do {
            _ = try await pending.value
            XCTFail("Stopping a partial reply must not finish the request")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .cancelled)
        }
    }

    func testMissingHelperThenEmptyLineReportDistinctFailures() async throws {
        let session = makeSession()
        let missing = ProcessConfiguration(executableURL: directory.appending(path: "missing-helper"))
        do {
            _ = try await session.send(Self.validate("missing"), configuration: missing)
            XCTFail("A missing helper must fail to launch")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .launchFailed)
        }

        let empty = try makeHelper(script: """
            IFS= read -r request
            printf '\\n'
            IFS= read -r next
            """)
        do {
            _ = try await session.send(Self.validate("empty"), configuration: empty)
            XCTFail("An empty line must fail the session")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .malformedOutput)
        }
    }

    /// An event for a request the app never sent is still a protocol violation.
    func testEventForARequestNeverSentFailsTheSession() async throws {
        let configuration = try makeHelper(script: """
            IFS= read -r first
            printf '{"protocolVersion":2,"requestId":"req-unknown","type":"request.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{}}\\n'
            /bin/sleep 5
            """)
        let session = makeSession()

        do {
            _ = try await session.send(Self.validate("req-B"), configuration: configuration)
            XCTFail("An event for an unknown request must fail the session.")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .malformedOutput)
        }
    }

    /// The engine answers a session's requests one after another. A validation that hangs on
    /// the trusted lists must not hold up another v2 request (a visible signature, a preview).
    func testHungValidationDoesNotBlockOtherV2Requests() async throws {
        executionTimeAllowance = 60
        let source = directory.appending(path: "dokument.pdf")
        try Data("%PDF-1.7\n%%EOF\n".utf8).write(to: source)
        let configuration = try makeHelper(script: """
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
              case "$line" in
                *'"operation":"VALIDATE"'*) /bin/sleep 30 ;;
                *)
                  printf '{"protocolVersion":2,"requestId":"%s","type":"preview.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{"name":"a.txt","mediaType":"text/plain","contentBase64":"YQ=="}}\\n' "$id"
                  printf '{"protocolVersion":2,"requestId":"%s","type":"request.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{}}\\n' "$id"
                  ;;
              esac
            done
            """)
        let engine = AutogramCLIEngine(configuration: configuration)
        let validation = Task { try await engine.validate(files: [PDFItemDescriptor(id: "tree", sourceURL: source)]) }
        defer { validation.cancel() }
        // Give the validation a head start, so it reaches the helper first.
        try await Task.sleep(for: .milliseconds(500))

        let started = ContinuousClock.now
        let preview = try await engine.previewEmbeddedDocument(sourceURL: source, named: "a.txt")

        XCTAssertLessThan(ContinuousClock.now - started, .seconds(10))
        XCTAssertEqual(preview.displayName, "a.txt")
        try? FileManager.default.removeItem(at: preview.url.deletingLastPathComponent())
        await engine.cancel()
    }

    /// A validation that timed out keeps running in the helper, which answers a session's
    /// requests one after another. The timeout must end that helper, so the next validation
    /// starts a fresh one instead of queueing behind the hung request and timing out too.
    func testValidationAfterATimeoutRunsOnAFreshHelper() async throws {
        executionTimeAllowance = 60
        let source = directory.appending(path: "dokument.pdf")
        try Data("%PDF-1.7\n%%EOF\n".utf8).write(to: source)
        let hung = directory.appending(path: "hung")
        let configuration = try makeHelper(script: """
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
              if [ ! -f '\(hung.path)' ]; then
                : > '\(hung.path)'
                /bin/sleep 30
              fi
              printf '{"protocolVersion":2,"requestId":"%s","type":"validation.completed","emittedAt":"2026-10-01T10:00:00Z","fileId":"tree","payload":{}}\\n' "$id"
              printf '{"protocolVersion":2,"requestId":"%s","type":"request.completed","emittedAt":"2026-10-01T10:00:00Z","payload":{}}\\n' "$id"
            done
            """)
        let engine = AutogramCLIEngine(configuration: configuration)
        let provider = EngineBridgeSigningProvider(engine: engine, validationTimeout: .seconds(1))

        let first = await provider.validateSignatureTree(in: source)
        XCTAssertEqual(first, .failed("Overenie podpisov trvalo príliš dlho. Výsledok je len štrukturálny."))

        let started = ContinuousClock.now
        let second = await provider.validateSignatureTree(in: source)

        XCTAssertEqual(second, .tree(SignatureTree(signatures: [], documents: [])))
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(10))
        await engine.cancel()
    }

    /// An eID that the helper once failed to open stayed unusable in that helper: on
    /// pfseform.financnasprava.sk every eForm signature failed with SIGNING_UNAVAILABLE and
    /// no BOK window, until the app was restarted, after which the same card signed at once
    /// (2026-10-15). So the next signature after such a failure starts a fresh helper.
    func testSignatureAfterSigningUnavailableRunsOnAFreshHelper() async throws {
        executionTimeAllowance = 60
        let source = directory.appending(path: "formular.xml")
        try Data("<dokument/>".utf8).write(to: source)
        let starts = directory.appending(path: "starts")
        let configuration = try makeHelper(script: """
            echo started >> '\(starts.path)'
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
              printf '{"protocolVersion":2,"requestId":"%s","type":"request.failed","emittedAt":"2026-10-15T16:08:00Z","payload":{"code":"SIGNING_UNAVAILABLE"}}\\n' "$id"
            done
            """)
        let engine = AutogramCLIEngine(configuration: configuration)

        for _ in 0..<2 {
            let request = EngineSigningRequest(sessionID: UUID(), driverID: "eid", certificateSerial: "*",
                                               pin: Secret("0"), files: [SigningFile(id: "form", sourceURL: source)],
                                               outputFormat: .asiceXAdES, eform: EFormSigningAttributes(),
                                               signatureLevelOverride: "XAdES_BASELINE_B")
            do {
                for try await _ in engine.sign(request: request) {}
                XCTFail("The signature must fail")
            } catch {}
        }

        let lines = try String(contentsOf: starts, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 2, "the second signature must not reuse the helper that failed")
        await engine.cancel()
    }

    /// The first eID signature in a helper worked, and the next one in the same helper failed
    /// at the card login 65 ms after the request, before any BOK window, with
    /// `LoginException <- PKCS11Exception [CKR_FUNCTION_FAILED]`; a fresh helper then signed
    /// at once (pfseform.financnasprava.sk, KV DPH right after DP DPH, 2026-11-25). Protocol
    /// v1 starts a helper per signature and never showed it, so every v2 eID signature gets
    /// its own helper, also after a success.
    func testEachEIDSignatureRunsOnAFreshHelper() async throws {
        executionTimeAllowance = 60
        let starts = try await signTwiceWithSucceedingHelper(driverID: "eid")
        XCTAssertEqual(starts, 2, "the second eID signature must not reuse the helper of the first")
    }

    /// Other cards keep the helper, so a stamped batch does not start the engine for every file.
    func testOtherCardsKeepTheHelperBetweenSignatures() async throws {
        executionTimeAllowance = 60
        let starts = try await signTwiceWithSucceedingHelper(driverID: "secure_store")
        XCTAssertEqual(starts, 1)
    }

    // MARK: - Helpers

    private func signTwiceWithSucceedingHelper(driverID: String) async throws -> Int {
        let source = directory.appending(path: "formular-\(driverID).xml")
        try Data("<dokument/>".utf8).write(to: source)
        let starts = directory.appending(path: "starts-\(driverID)")
        let configuration = try makeHelper(script: """
            echo started >> '\(starts.path)'
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
              printf '{"protocolVersion":2,"requestId":"%s","type":"request.completed","emittedAt":"2026-11-25T16:40:00Z","payload":{}}\\n' "$id"
            done
            """)
        let engine = AutogramCLIEngine(configuration: configuration)
        for _ in 0..<2 {
            let request = EngineSigningRequest(sessionID: UUID(), driverID: driverID, certificateSerial: "*",
                                               pin: Secret("0"), files: [SigningFile(id: "form", sourceURL: source)],
                                               outputFormat: .asiceXAdES, eform: EFormSigningAttributes(),
                                               signatureLevelOverride: "XAdES_BASELINE_B")
            for try await _ in engine.sign(request: request) {}
        }
        await engine.cancel()
        return try String(contentsOf: starts, encoding: .utf8).split(separator: "\n").count
    }

    private static func validate(_ requestID: String) -> MachineV2Request {
        MachineV2Request(protocolVersion: 2, requestID: requestID, operation: .validate, payload: [:])
    }

    private func makeSession() -> MachineSessionProcess {
        let session = MachineSessionProcess()
        sessions.append(session)
        return session
    }

    /// The form preview goes to the engine with the eForm attributes the signature carries
    /// and comes back as the engine rendered it.
    func testFormVisualizationCarriesTheEFormAndDecodesTheRenderedForm() async throws {
        let source = directory.appending(path: "Oznamenie.xml")
        try Data("<a/>".utf8).write(to: source)
        let captured = directory.appending(path: "request.json")
        let configuration = try makeHelper(script: """
            while IFS= read -r line; do
              printf '%s\\n' "$line" > '\(captured.path)'
              id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
              printf '{"protocolVersion":2,"requestId":"%s","type":"visualization.completed","emittedAt":"2026-12-08T10:00:00Z","payload":{"kind":"HTML","content":"<h1>ACME</h1>","bytes":13}}\\n' "$id"
              printf '{"protocolVersion":2,"requestId":"%s","type":"request.completed","emittedAt":"2026-12-08T10:00:00Z","payload":{}}\\n' "$id"
            done
            """)
        let engine = AutogramCLIEngine(configuration: configuration)

        let visualization = try await engine.visualizeForm(
            sourceURL: source,
            eform: EFormSigningAttributes(transformation: "<xsl:stylesheet/>", identifier: "http://schemas.gov.sk/form/x/1.5"))

        XCTAssertEqual(visualization, .html("<h1>ACME</h1>"))
        let line = try String(contentsOf: captured, encoding: .utf8)
        XCTAssertTrue(line.contains(#""operation":"VISUALIZE""#))
        XCTAssertTrue(line.contains(Data("<xsl:stylesheet/>".utf8).base64EncodedString()))
        XCTAssertTrue(line.contains("Oznamenie.xml"))
        await engine.stopFormPreview()
    }

    func testFormVisualizationPayloadsDecode() throws {
        XCTAssertEqual(try FormVisualization.decode(payload: ["kind": .string("TXT"), "content": .string("t")]), .text("t"))
        XCTAssertEqual(
            try FormVisualization.decode(payload: [
                "kind": .string("TXT"), "content": .string("t"), "page": .string("<p/>"),
                "pageOmits": .array([.string("Rok: 2026")]),
            ]),
            .page(FormPage(html: "<p/>", signedText: "t", omitted: ["Rok: 2026"])))
        XCTAssertEqual(FormPage(html: "", signedText: "", omitted: ["Rok: 2026"]).omissionNotice,
                       "Na tejto stránke chýba Rok: 2026. Pozrite aj podpisovaný text.")
        XCTAssertNil(FormPage(html: "", signedText: "", omitted: []).omissionNotice)
        XCTAssertEqual(try FormVisualization.decode(payload: ["kind": .string("NONE")]), FormVisualization.none)
        XCTAssertEqual(try FormVisualization.decode(payload: ["kind": .string("UNSUPPORTED"),
                                                              "destinationType": .string("FO")]),
                       .unsupported(destinationType: "FO"))
        XCTAssertThrowsError(try FormVisualization.decode(payload: ["kind": .string("HTML")]))
        XCTAssertThrowsError(try FormVisualization.decode(payload: ["kind": .string("PDF")]))
    }

    private func makeHelper(script body: String) throws -> ProcessConfiguration {
        let helper = directory.appending(path: "fake-helper.sh")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        return ProcessConfiguration(executableURL: helper, timeout: .seconds(20))
    }
}
