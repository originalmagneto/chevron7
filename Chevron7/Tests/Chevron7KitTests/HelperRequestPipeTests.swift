// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import os
import XCTest
@testable import Chevron7Kit

final class HelperRequestPipeTests: XCTestCase {
    private var directory: URL!
    private let payload: [String: JSONValue] = ["padding": .string(String(repeating: "abc123", count: 180_000))]

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "helper-input-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testWithdrawingAFullPipeNeverCompletesJSONAtEOF() throws {
        // A 64 KiB pipe can accept this entire object without its newline.
        let pipe = Pipe()
        let input = try XCTUnwrap(HelperRequestPipe(pipe.fileHandleForWriting, writable: {}))
        let frame = Data(("{\"probe\":\"" + String(repeating: "A", count: 65_536 - 12) + "\"}").utf8)
        try input.send(frame, id: "boundary")
        let delivery = input.withdraw("boundary")
        input.close()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        if delivery == .sent {
            XCTAssertEqual(bytes, frame + Data([10]))
        } else {
            XCTAssertLessThan(bytes.count, frame.count)
            XCTAssertThrowsError(try JSONSerialization.jsonObject(with: bytes))
        }
    }

    func testCancelledSignBeforeLaunchAndWhileWaitingForPermitNeverReachesHelper() async throws {
        let log = directory.appending(path: "requests")
        let release = directory.appending(path: "release")
        let config = try helper("""
            echo launched >> '\(log.path)'
            while IFS= read -r line; do
                case "$line" in
                    *'"requestId":"first"'*) id=first ;;
                    *'"requestId":"next"'*) id=next ;;
                    *) echo unexpected >> '\(log.path)'; exit 7 ;;
                esac
                echo "$id" >> '\(log.path)'
                if [ "$id" = first ]; then
                    : > '\(directory.appending(path: "attempts").path)'
                    for i in {1..100}; do
                        [ -f '\(release.path)' ] && break
                        /bin/sleep 0.05
                    done
                fi
                printf '{"protocolVersion":2,"type":"request.completed","requestId":"%s","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n' "$id"
            done
            """)
        let session = MachineSessionProcess()
        @Sendable func request(_ id: String) async throws -> [MachineV2Event] {
            let sign = MachineV2Request(protocolVersion: 2, requestID: id, operation: .sign, payload: [:])
            return try await session.send(sign, configuration: config)
        }
        let alreadyCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await request("before")
        }
        do {
            _ = try await alreadyCancelled.value
            XCTFail("An already cancelled request must not launch the helper")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .cancelled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))

        let first = Task { try await request("first") }
        try await waitForMarker()
        let blocked = Task { try await request("waiting") }
        try await session.waitForPendingRequests(2)
        blocked.cancel()
        try Data().write(to: release)
        _ = try await first.value
        do {
            _ = try await blocked.value
            XCTFail("A cancelled waiter must release the permit without signing")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .cancelled)
        }
        let next = try await request("next")
        XCTAssertEqual(next.map(\.requestID), ["next"])
        await session.stop()
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "launched\nfirst\nnext\n")
    }

    /// Stop returns while the old request is still preparing its timestamp settings.
    /// A freshly submitted request can then wait behind it, but only that one may launch.
    func testStopDuringPreparationRejectsStaleSignaturesInBothProtocols() async throws {
        for version in [1, 2] {
            let log = directory.appending(path: "dispatch-\(version)")
            let config = try helper("""
                echo launched >> '\(log.path)'
                IFS= read -r line || exit 7
                id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
                echo "$id" >> '\(log.path)'
                if [ "$4" = 1 ]; then
                    printf '{"protocolVersion":1,"type":"session.completed","sessionId":"%s","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n' "$id"
                else
                    printf '{"protocolVersion":2,"type":"request.completed","requestId":"%s","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n' "$id"
                fi
                """)
            let held = HeldTimestamp()
            let engine = AutogramCLIEngine(configuration: config, timestampSourceProvider: held)
            let file = directory.appending(path: "form-\(version).xml")
            try Data("<form/>".utf8).write(to: file)
            func sign(_ id: UUID, timestamp: Bool) -> AsyncThrowingStream<SigningEvent, Error> {
                engine.sign(request: EngineSigningRequest(
                    sessionID: id, driverID: "test", certificateSerial: "*", pin: Secret(""),
                    files: [SigningFile(id: id.uuidString, sourceURL: file)], outputFormat: .asiceXAdES,
                    eform: version == 2 ? EFormSigningAttributes() : nil,
                    signatureLevelOverride: timestamp ? "XAdES_BASELINE_T" : "XAdES_BASELINE_B"))
            }
            let stale = sign(UUID(), timestamp: true)
            let preparing = await Task.detached { held.waitForLoad() }.value
            guard preparing else { return XCTFail("The request never started preparing") }
            await engine.stopSigning()
            let freshID = UUID()
            let fresh = sign(freshID, timestamp: false)
            held.resume.signal()
            do {
                for try await _ in stale {}
                XCTFail("The stopped request must not be sent")
            } catch CLIProcessFailure.cancelled where version == 1 {
            } catch MachineSessionProcessFailure.cancelled where version == 2 {}
            for try await _ in fresh {}
            await engine.cancel()
            XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "launched\n\(freshID.uuidString)\n")
        }
    }

    private final class HeldTimestamp: TimestampSourceProviding, @unchecked Sendable {
        private let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)

        func waitForLoad() -> Bool { entered.wait(timeout: .now() + 3) == .success }

        func load() -> TimestampSourceConfiguration {
            entered.signal()
            _ = resume.wait(timeout: .now() + 5)
            return .automatic
        }

        func credential(for provider: CustomTimestampProviderConfiguration) throws -> Secret? { nil }
    }

    func testStopSigningDoesNotStartAnAlreadyQueuedSignature() async throws {
        try await checkInterruptedSignature(version: 2, stop: true)
    }

    func testLosingTheReplyToADeliveredSignatureStopsQueuedSignatures() async throws {
        for version in [1, 2] {
            try await checkInterruptedSignature(version: version, stop: false)
        }
    }

    private func checkInterruptedSignature(version: Int, stop: Bool) async throws {
        let log = directory.appending(path: "attempts")
        defer { try? FileManager.default.removeItem(at: log) }
        let release = directory.appending(path: "release-\(version)")
        let first = UUID(), queued = UUID(), fresh = UUID()
        let unconfirmed = OSAllocatedUnfairLock(initialState: [UUID]())
        let config = try helper("""
            IFS= read -r line
            id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
            echo "$id" >> '\(log.path)'
            if [ "$id" = '\(first.uuidString)' ]; then
                for i in {1..300}; do [ -f '\(release.path)' ] && break; /bin/sleep 0.01; done
                if [ "$4" = 1 ]; then
                    printf '{"protocolVersion":1,"type":"session.completed","sessionId":"wrong","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
                else
                    printf '{"protocolVersion":'
                fi
                exit 0
            fi
            if [ "$4" = 1 ]; then
                printf '{"protocolVersion":1,"type":"session.completed","sessionId":"%s","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n' "$id"
            else
                printf '{"protocolVersion":2,"type":"request.completed","requestId":"%s","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n' "$id"
            fi
            """)
        let engine = AutogramCLIEngine(configuration: config)
        let file = directory.appending(path: "form.xml")
        try Data("<form/>".utf8).write(to: file)
        func sign(_ id: UUID) -> AsyncThrowingStream<SigningEvent, Error> {
            engine.sign(request: EngineSigningRequest(
                sessionID: id, driverID: "test", certificateSerial: "*", pin: Secret(""),
                files: [SigningFile(id: id.uuidString, sourceURL: file)], outputFormat: .asiceXAdES,
                eform: version == 2 ? EFormSigningAttributes() : nil, signatureLevelOverride: "XAdES_BASELINE_B",
                onUnconfirmedDelivery: { unconfirmed.withLock { $0.append(id) } }))
        }
        let active = sign(first)
        try await waitForMarker()
        let pending = sign(queued)
        if stop { await engine.stopSigning() } else { try Data().write(to: release) }
        do {
            for try await _ in active {}
            XCTFail("An interrupted request cannot report success")
        } catch let error as MachineSessionProcessFailure {
            XCTAssertEqual(error, stop ? .cancelled : .resultUnknown)
        } catch {
            XCTFail("Unexpected delivery state: \(error)")
        }
        do {
            for try await _ in pending {}
            XCTFail("No queued signature may run after an interruption")
        } catch is CancellationError {}
        for try await _ in sign(fresh) {}
        await engine.cancel()
        let sent = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(sent, [first.uuidString, fresh.uuidString])
        XCTAssertEqual(unconfirmed.withLock { $0 }, stop ? [] : [first])
    }

    func testPartialEmbeddedPreviewTimeoutDoesNotInterruptADeliveredSignature() async throws {
        let log = directory.appending(path: "attempts")
        let release = directory.appending(path: "release")
        let id = UUID()
        let config = try helper("""
            if [ -e '\(log.path)' ]; then exec /bin/sleep 3; fi
            IFS= read -r line
            case "$line" in *'"operation":"SIGN"'*) echo sign >> '\(log.path)' ;; *) exit 7 ;; esac
            for i in {1..300}; do [ -f '\(release.path)' ] && break; /bin/sleep 0.01; done
            printf '{"protocolVersion":2,"type":"request.completed","requestId":"\(id.uuidString)","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
            """, timeout: .milliseconds(500))
        let engine = AutogramCLIEngine(configuration: config)
        let file = directory.appending(path: "form.xml")
        try Data("<form/>".utf8).write(to: file)
        let sign = engine.sign(request: EngineSigningRequest(
            sessionID: id, driverID: "test", certificateSerial: "*", pin: Secret(""),
            files: [SigningFile(id: "form", sourceURL: file)], outputFormat: .asiceXAdES,
            eform: EFormSigningAttributes(), signatureLevelOverride: "XAdES_BASELINE_B"))
        try await waitForMarker()
        do {
            _ = try await engine.previewEmbeddedDocument(sourceURL: file, named: String(repeating: "A", count: 1_048_576))
            XCTFail("The preview helper never read its request")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .requestFailed(code: "HELPER_INPUT_TIMEOUT"))
        }
        try Data().write(to: release)
        for try await _ in sign {}
        await engine.cancel()
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "sign\n")
    }

    func testStopWithdrawsTokenWaiters() async throws {
        try await checkInterruptedSession(.stop)
    }

    func testPartialCancellationPreservesOtherDeliveryStates() async throws {
        try await checkInterruptedSession(.cancel)
    }

    func testPartialTimeoutPreservesOtherDeliveryStates() async throws {
        try await checkInterruptedSession(.timeout)
    }

    private enum Interruption { case stop, cancel, timeout }

    private func checkInterruptedSession(_ interruption: Interruption) async throws {
        let log = directory.appending(path: "attempts")
        let config = try helper("""
            IFS= read -r line
            case "$line" in
                *'"requestId":"first"'*) echo first >> '\(log.path)'; exec /bin/sleep 4 ;;
                *'"requestId":"fresh"'*) echo fresh >> '\(log.path)' ;;
                *) echo unexpected >> '\(log.path)'; exit 7 ;;
            esac
            printf '{"protocolVersion":2,"type":"request.completed","requestId":"fresh","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
            """)
        let session = MachineSessionProcess()
        @Sendable func send(_ id: String, _ operation: MachineV2Operation,
                            payload: [String: JSONValue] = [:], timeout: Duration = .seconds(8)) async throws -> [MachineV2Event] {
            let request = MachineV2Request(protocolVersion: 2, requestID: id, operation: operation, payload: payload)
            let settings = ProcessConfiguration(executableURL: config.executableURL, timeout: timeout)
            return try await session.send(request, configuration: settings)
        }
        func expect(_ task: Task<[MachineV2Event], Error>, _ expected: MachineSessionProcessFailure) async throws {
            do {
                _ = try await task.value
                XCTFail("An interrupted request cannot report success")
            } catch let failure as MachineSessionProcessFailure {
                XCTAssertEqual(failure, expected)
            }
        }

        let first = Task { try await send("first", .sign) }
        try await waitForMarker()
        let waiting = Task { try await send("waiting", .sign) }
        try await session.waitForPendingRequests(2)
        if interruption == .stop {
            await session.stop()
            try await expect(first, .cancelled)
            try await expect(waiting, .cancelled)
        } else {
            let budget: Duration = interruption == .timeout ? .milliseconds(500) : .seconds(8)
            let partial = Task { [payload] in try await send("large", .preview, payload: payload, timeout: budget) }
            try await session.waitForPendingRequests(3)
            let queued = Task { try await send("queued", .preview) }
            try await session.waitForPendingRequests(4)
            if interruption == .cancel { partial.cancel() }
            try await expect(partial, interruption == .cancel ? .cancelled : .requestFailed(code: "HELPER_INPUT_TIMEOUT"))
            try await expect(first, .resultUnknown)
            try await expect(queued, .notDelivered)
            try await expect(waiting, .notDelivered)
        }
        let fresh = try await send("fresh", .sign)
        await session.stop()
        XCTAssertEqual(fresh.map(\.requestID), ["fresh"])
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "first\nfresh\n")
    }

    func testOneShotTimeoutDuringWriteDoesNotReplay() async throws {
        try await checkOneShot(cancel: false)
    }

    func testOneShotCancellationDuringWriteDoesNotReplay() async throws {
        try await checkOneShot(cancel: true)
    }

    func testSessionTimeoutDuringWriteDoesNotReplay() async throws {
        try await checkSession(cancel: false)
    }

    func testSessionCancellationDuringWriteDoesNotReplay() async throws {
        try await checkSession(cancel: true)
    }

    private func checkOneShot(cancel: Bool) async throws {
        let config = try stalledHelper(cancel: cancel)
        let runner = CLIProcessRunner()
        let large = MachineRequest(protocolVersion: 1, requestID: "large", operation: .inspect, payload: payload)
        let start = ContinuousClock.now
        let stream = await runner.run(request: large, configuration: config)
        if cancel {
            try await waitForMarker()
            await runner.cancel()
        }
        do {
            for try await _ in stream { XCTFail("No complete request was sent") }
            XCTFail("A stalled write must fail")
        } catch let failure as CLIProcessFailure {
            XCTAssertEqual(failure, cancel ? .cancelled : .timedOut)
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        var events: [MachineEvent] = []
        for try await event in await runner.run(request: .capabilities(requestID: "next"), configuration: config) {
            events.append(event)
        }
        XCTAssertEqual(events.map(\.sessionID), ["next"])
        try checkAttempts()
    }

    private func checkSession(cancel: Bool) async throws {
        let config = try stalledHelper(cancel: cancel)
        let session = MachineSessionProcess()
        let large = MachineV2Request(protocolVersion: 2, requestID: "large", operation: .inspect, payload: payload)
        let start = ContinuousClock.now
        let pending = Task { try await session.send(large, configuration: config) }
        if cancel {
            try await waitForMarker()
            pending.cancel()
        }
        do {
            _ = try await pending.value
            XCTFail("A stalled write must fail")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, cancel ? .cancelled : .requestFailed(code: "HELPER_INPUT_TIMEOUT"))
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        let events = try await session.send(.inspect(requestID: "next"), configuration: config)
        XCTAssertEqual(events.map(\.requestID), ["next"])
        await session.stop()
        try checkAttempts()
    }

    /// The peer accepts one byte, then holds the input open for four seconds. Any
    /// subsequent invocation must be a fresh, explicit request, never a retry.
    private func stalledHelper(cancel: Bool) throws -> ProcessConfiguration {
        let log = directory.appending(path: "attempts")
        return try helper("""
            if [ ! -f '\(log.path)' ]; then
                /bin/dd bs=1 count=1 of=/dev/null 2>/dev/null
                echo partial > '\(log.path)'
                exec /bin/sleep 4
            fi
            IFS= read -r line
            case "$line" in
                *'"requestId":"next"'*) echo next >> '\(log.path)' ;;
                *) echo replay >> '\(log.path)'; exit 7 ;;
            esac
            if [ "$4" = "1" ]; then
                printf '{"protocolVersion":1,"type":"session.completed","sessionId":"next","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
            else
                printf '{"protocolVersion":2,"type":"request.completed","requestId":"next","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
            fi
            """, timeout: cancel ? .seconds(8) : .milliseconds(500))
    }

    private func checkAttempts() throws {
        let attempts = try String(contentsOf: directory.appending(path: "attempts"), encoding: .utf8)
        XCTAssertEqual(attempts, "partial\nnext\n")
    }

    func testOneShotLargeWriteArrivesIntact() async throws {
        let captured = directory.appending(path: "received")
        let config = try helper("""
            /bin/cat > '\(captured.path)'
            printf '{"protocolVersion":1,"type":"session.completed","sessionId":"large","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n'
            """)
        let runner = CLIProcessRunner()
        let large = MachineRequest(protocolVersion: 1, requestID: "large", operation: .inspect, payload: payload)
        var events: [MachineEvent] = []
        for try await event in await runner.run(request: large, configuration: config) { events.append(event) }
        XCTAssertEqual(events.map(\.type), [.sessionCompleted])
        let received = try Data(contentsOf: captured)
        XCTAssertTrue(try JSONDecoder().decode(MachineRequest.self, from: received) == large)
        XCTAssertEqual(received.last, 10)
    }

    func testBackedUpSessionSkipsCancelledLineAndDeliversOthersInOrder() async throws {
        let captured = directory.appending(path: "received")
        let released = directory.appending(path: "release")
        let config = try helper("""
            : > '\(directory.appending(path: "attempts").path)'
            for i in {1..100}; do
                [ -f '\(released.path)' ] && break
                /bin/sleep 0.05
            done
            /usr/bin/head -n 2 > '\(captured.path)'
            for id in first last; do
                printf '{"protocolVersion":2,"type":"request.completed","requestId":"%s","emittedAt":"2026-10-07T10:00:00Z","payload":{}}\\n' "$id"
            done
            """)
        let session = MachineSessionProcess()
        let first = MachineV2Request(protocolVersion: 2, requestID: "first", operation: .inspect, payload: payload)
        let last = MachineV2Request(protocolVersion: 2, requestID: "last", operation: .inspect, payload: payload)
        let pending = Task { try await session.send(first, configuration: config) }
        try await waitForMarker()
        // The unsent request and its replacement deliberately reuse a wire ID.
        let cancelled = Task { try await session.send(.inspect(requestID: "last"), configuration: config) }
        try await session.waitForPendingRequests(2)
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("A queued cancelled line must be discarded")
        } catch let failure as MachineSessionProcessFailure {
            XCTAssertEqual(failure, .cancelled)
        }
        try Data().write(to: released)
        let secondResult = try await session.send(last, configuration: config)
        let firstResult = try await pending.value
        XCTAssertEqual(firstResult.map(\.requestID), ["first"])
        XCTAssertEqual(secondResult.map(\.requestID), ["last"])
        await session.stop()
        let lines = try Data(contentsOf: captured).split(separator: 10)
        XCTAssertEqual(lines.count, 2)
        for (line, expected) in zip(lines, [first, last]) {
            XCTAssertTrue(try JSONDecoder().decode(MachineV2Request.self, from: line) == expected)
        }
    }

    private func waitForMarker() async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: directory.appending(path: "attempts").path) {
            guard ContinuousClock.now < deadline else { throw CLIProcessFailure.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func helper(_ script: String, timeout: Duration = .seconds(8)) throws -> ProcessConfiguration {
        let url = directory.appending(path: "helper.sh")
        try Data("#!/bin/bash\n\(script)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return ProcessConfiguration(executableURL: url, timeout: timeout)
    }
}

extension MachineSessionProcess {
    func waitForPendingRequests(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while pendingRequestCount < count {
            guard ContinuousClock.now < deadline else { throw CLIProcessFailure.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
