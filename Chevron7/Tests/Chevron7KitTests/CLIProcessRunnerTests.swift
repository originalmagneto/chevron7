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

    /// Keep each event below the production 1 MiB line limit. The helper exits after
    /// writing the terminal event, but its child keeps stdout and stderr open.
    /// For five larger runs, use CHEVRON7_STRESS_INSPECT=1 or =many for more decoding work.
    func testLargeInspectionDrainsInOrderWithASlowConsumerAfterExit() async throws {
        let (count, repeats, attempts) = switch ProcessInfo.processInfo.environment["CHEVRON7_STRESS_INSPECT"] {
        case "1": (16, 24_000, 5)
        case "many": (4096, 80, 5)
        default: (6, 24_000, 1)
        }
        let reply = directory.appending(path: "large.jsonl")
        let contents = (0..<count).map { String(repeating: "batch-\($0)-0123456789ABCDE-", count: repeats) }
        var lines = [#"{"protocolVersion":1,"type":"session.started","sessionId":"large","emittedAt":"2026-10-07T10:00:00Z","payload":{}}"#]
        for (index, content) in contents.enumerated() {
            lines.append("""
                {"protocolVersion":1,"type":"inspection.completed","sessionId":"large","emittedAt":"2026-10-07T10:00:00Z","fileId":"doc-\(index)","payload":{"text":"\(content)"}}
                """)
        }
        let bytes = Data((lines.joined(separator: "\n") + "\n").utf8)
        try bytes.write(to: reply)
        let marker = directory.appending(path: "written")
        let configuration = try makeHelper(script: """
            IFS= read -r request
            /bin/sleep 6 &
            /bin/cat '\(reply.path)' || exit 7
            : > '\(marker.path)'
            printf '{"protocolVersion":1,"type":"session.completed","sessionId":"large","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
            exit 0
            """)
        let runner = CLIProcessRunner()
        for attempt in 1...attempts {
            if attempt > 1 { try FileManager.default.removeItem(at: marker) }
            let start = ContinuousClock.now
            let stream = await runner.run(request: Self.request("large", .inspect), configuration: configuration)
            while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now - start < .seconds(5) {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
            let written = ContinuousClock.now
            // Do not start consuming events until well past the post-exit grace period.
            try await Task.sleep(for: .milliseconds(500))
            var events: [MachineEvent] = []
            for try await event in stream { events.append(event) }
            let duration = ContinuousClock.now - start
            XCTAssertEqual(events.count, count + 2)
            XCTAssertEqual(events.first?.type, .sessionStarted)
            XCTAssertEqual(events.last?.type, .sessionCompleted)
            for (index, event) in events.dropFirst().prefix(count).enumerated() {
                XCTAssertEqual(event.type, .inspectionCompleted)
                XCTAssertEqual(event.fileID, "doc-\(index)")
                XCTAssertTrue(event.payload["text"] == .string(contents[index]), "Corrupt content for doc-\(index)")
            }
            if attempts > 1 {
                print("V1 attempt \(attempt) bytes \(bytes.count) wrote \(written - start) received \(events.count) in \(duration)")
            }
        }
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

    func testInspectionUsesLastCompletionPerIDInRequestedOrder() async throws {
        let files = try await inspect(["b", "missing", "a", "b"], replies: """
            emit '"type":"inspection.completed","fileId":"a","payload":{"documents":[{"name":"a.pdf"}]}'
            emit '"type":"inspection.completed","fileId":"b","payload":{"documents":[{"name":"old.pdf"}]}'
            emit '"type":"file.failed","fileId":"missing","payload":{}'
            emit '"type":"inspection.completed","fileId":"other","payload":{}'
            emit '"type":"inspection.completed","fileId":"b","payload":{"signatures":[{"id":"sig"}],"documents":[{"name":"b.pdf"}]}'
            emit '"type":"file.failed","fileId":"b","payload":{}'
            """)
        XCTAssertEqual(files.map(\.id), ["b", "missing", "a", "b"])
        XCTAssertEqual(files.map(\.isSignable), [true, false, true, true])
        XCTAssertEqual(files.map(\.documents), [["b.pdf"], [], ["a.pdf"], ["b.pdf"]])
        XCTAssertEqual(files.map { $0.signatures.map(\.id) }, [["sig"], [], [], ["sig"]])
    }

    func testInspectionWithNoCompletedFilesDoesNotClaimSuccess() async throws {
        let missing = try await inspect(["a"], replies: "")
        XCTAssertEqual(missing, [InspectedPDF(id: "a", isSignable: false)])
        let empty = try await inspect([], replies: "")
        XCTAssertTrue(empty.isEmpty)
    }

    func testMalformedInspectionStillRejectsTheWholeReply() async throws {
        do {
            _ = try await inspect(["a"], replies: """
                emit '"type":"inspection.completed","fileId":"a","payload":{}'
                emit '"type":"inspection.completed","payload":{}'
                exit 0
                """)
            XCTFail("A missing file ID must fail decoding before matching results")
        } catch let failure as CLIProcessFailure {
            XCTAssertEqual(failure, .malformedOutput)
        }
    }

    private func inspect(_ ids: [String], replies: String) async throws -> [InspectedPDF] {
        struct NoTimestampSource: TimestampSourceProviding {
            func load() -> TimestampSourceConfiguration { .automatic }
            func credential(for provider: CustomTimestampProviderConfiguration) throws -> Secret? { nil }
        }
        let configuration = try makeHelper(script: """
            IFS= read -r line
            id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
            emit() { printf '{"protocolVersion":1,"sessionId":"%s","emittedAt":"2026-10-07T10:00:00Z",%s}\\n' "$id" "$1"; }
            \(replies)
            emit '"type":"session.completed","payload":{}'
            """)
        let engine = AutogramCLIEngine(configuration: configuration, timestampSourceProvider: NoTimestampSource())
        let files = ids.map { PDFItemDescriptor(id: $0, sourceURL: directory.appending(path: "\($0).pdf")) }
        let results = try await engine.inspect(files: files)
        XCTAssertEqual(results.count, 1)
        return try XCTUnwrap(results.first).files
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
        XCTAssertTrue(HelperErrorLog.isPublicFailureLine("Signing timing: preflight 12 ms, card session 9100 ms"))
        XCTAssertFalse(HelperErrorLog.isPublicFailureLine("INFO Loading /Users/someone/Desktop/zmluva.pdf"))
    }
}
