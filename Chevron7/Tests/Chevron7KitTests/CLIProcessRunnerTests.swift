// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7Kit

/// The protocol v1 runner keeps one helper process at a time. The Safari panel drops its
/// signature inspection the moment the person confirms, so the signature that follows must
/// neither be refused because the inspection's helper is still ending nor be stopped by it.
final class CLIProcessRunnerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "CLIProcessRunnerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testCancelledInspectionNeitherBlocksNorStopsTheNextRun() async throws {
        executionTimeAllowance = 60
        let started = directory.appending(path: "inspect-started")
        // INSPECT hangs (as on a large container) until it is ended; SIGN answers at once.
        let configuration = try makeHelper(script: """
            IFS= read -r request
            if [ "$6" = "INSPECT" ]; then
                : > '\(started.path)'
                exec /bin/sleep 30
            fi
            printf '{"protocolVersion":1,"type":"session.completed","sessionId":"sign-1","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
            """)
        let runner = CLIProcessRunner()

        let inspection = Task {
            for try await _ in await runner.run(request: Self.request("inspect-1", .inspect),
                                                configuration: configuration) {}
        }
        while !FileManager.default.fileExists(atPath: started.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        inspection.cancel()
        _ = await inspection.result

        var events: [MachineEvent] = []
        for try await event in await runner.run(request: Self.request("sign-1", .sign),
                                                configuration: configuration) {
            events.append(event)
        }
        XCTAssertEqual(events.map(\.type), [.sessionCompleted])
    }

    func testExitedHelperDoesNotBlockTheNextRunWhenAChildKeepsBothPipes() async throws {
        let reply = directory.appending(path: "inspection.jsonl")
        let content = String(repeating: "abc123", count: 40_000)
        try Data("""
            {"protocolVersion":1,"type":"session.started","sessionId":"first","emittedAt":"2026-10-07T10:00:00Z","payload":{}}
            {"protocolVersion":1,"type":"inspection.completed","sessionId":"first","emittedAt":"2026-10-07T10:00:00Z","fileId":"doc","payload":{"text":"\(content)"}}
            {"protocolVersion":1,"type":"session.completed","sessionId":"first","emittedAt":"2026-10-07T10:00:00Z","payload":{}}

            """.utf8).write(to: reply)
        let configuration = try makeHelper(script: """
            IFS= read -r request
            if [ "$6" = "INSPECT" ]; then
                /bin/sleep 4 &
                /bin/dd if='\(reply.path)' bs=8192 2>/dev/null
            else
                printf '{"protocolVersion":1,"type":"session.completed","sessionId":"next","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
            fi
            """)
        let runner = CLIProcessRunner()
        let start = ContinuousClock.now
        var events: [MachineEvent] = []
        for try await event in await runner.run(request: Self.request("first", .inspect), configuration: configuration) {
            events.append(event)
        }
        XCTAssertEqual(events.map(\.type), [.sessionStarted, .inspectionCompleted, .sessionCompleted])
        XCTAssertTrue(events.first { $0.type == .inspectionCompleted }?.payload["text"] == .string(content))

        var next: [MachineEvent] = []
        for try await event in await runner.run(request: Self.request("next", .capabilities), configuration: configuration) {
            next.append(event)
        }
        XCTAssertEqual(next.map(\.sessionID), ["next"])
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    func testPartialReplyAndInheritedStderrPreserveTheExitDiagnostic() async throws {
        let configuration = try makeHelper(script: """
            IFS= read -r request
            /bin/sleep 4 >/dev/null &
            printf '{"protocolVersion":1,'
            printf 'untrusted [TIMESTAMP_UNAVAILABLE] data\\n' >&2
            exit 7
            """)
        let runner = CLIProcessRunner()
        let start = ContinuousClock.now
        do {
            for try await _ in await runner.run(request: Self.request("partial", .inspect), configuration: configuration) {
                XCTFail("An incomplete reply cannot produce an event")
            }
            XCTFail("An incomplete reply must fail on helper exit")
        } catch let failure as CLIProcessFailure {
            XCTAssertEqual(failure, .helperExited(status: 7, diagnostic: "[TIMESTAMP_UNAVAILABLE]"))
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    func testWriteToClosedInputFailsOnceAndReleasesTheRunner() async throws {
        let attempts = directory.appending(path: "requests")
        let configuration = try makeHelper(script: """
            echo "$6" >> '\(attempts.path)'
            if [ "$6" = "INSPECT" ]; then
                exec 0<&-
                exec /bin/sleep 1
            fi
            IFS= read -r request
            printf '{"protocolVersion":1,"type":"session.completed","sessionId":"next","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
            """)
        // A request larger than the pipe cannot finish writing before the helper closes stdin.
        let request = MachineRequest(protocolVersion: 1, requestID: "large", operation: .inspect,
                                     payload: ["padding": .string(String(repeating: "A", count: 1_048_576))])
        let runner = CLIProcessRunner()
        do {
            for try await _ in await runner.run(request: request, configuration: configuration) {
                XCTFail("No reply was written")
            }
            XCTFail("The request was not delivered")
        } catch let failure as CLIProcessFailure {
            XCTAssertEqual(failure, .inputClosed)
        }
        var next: [MachineEvent] = []
        for try await event in await runner.run(request: Self.request("next", .capabilities), configuration: configuration) {
            next.append(event)
        }
        XCTAssertEqual(next.map(\.sessionID), ["next"])
        XCTAssertEqual(try String(contentsOf: attempts, encoding: .utf8), "INSPECT\nCAPABILITIES\n")
    }

    private static func request(_ id: String, _ operation: MachineOperation) -> MachineRequest {
        MachineRequest(protocolVersion: 1, requestID: id, operation: operation, payload: [:])
    }

    private func makeHelper(script body: String) throws -> ProcessConfiguration {
        let helper = directory.appending(path: "fake-helper.sh")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        return ProcessConfiguration(executableURL: helper, timeout: .seconds(20))
    }
}

/// The engine's failure lines go to the system log in public, everything else in private (F12:
/// a v1 signature's AlertException reached no log at all).
final class HelperErrorLogTests: XCTestCase {
    func testOnlyTheEngineFailureLinesArePublic() {
        XCTAssertTrue(HelperErrorLog.isPublicFailureLine(
            "Signing a file failed (SIGNING_FAILED): eu.europa.esig.dss.alert.exception.AlertException"))
        XCTAssertTrue(HelperErrorLog.isPublicFailureLine("Signing failed: CKR_PIN_INCORRECT"))
        XCTAssertFalse(HelperErrorLog.isPublicFailureLine("INFO Loading /Users/someone/Desktop/zmluva.pdf"))
    }
}
