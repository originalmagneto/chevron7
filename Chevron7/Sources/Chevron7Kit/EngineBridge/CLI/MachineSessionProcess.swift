// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Identity
import Darwin
import Foundation
import os

enum MachineSessionProcessFailure: Error, Sendable, Equatable {
    case launchFailed
    case malformedOutput
    case helperExited(status: Int32)
    case requestFailed(code: String)
    case cancelled
}

actor MachineSessionProcess {
    private struct ActiveProcess {
        let id: UUID
        let process: Process
        let input: FileHandle
        let outputReader: Task<Void, Never>
        let error: FileHandle
        var outputBuffer = Data()
    }

    private struct PendingRequest {
        var events: [MachineV2Event]
        let continuation: CheckedContinuation<[MachineV2Event], Error>
    }

    private var activeProcess: ActiveProcess?
    private var pendingRequests: [String: PendingRequest] = [:]
    /// Requests the app cancelled while the engine still runs them. Their late events are
    /// dropped until the request's terminal event, instead of failing the whole session.
    private var cancelledRequestIDs: Set<String> = []
    private var tokenOperationHeld = false
    private var tokenOperationWaiters: [CheckedContinuation<Void, Error>] = []

    func send(
        _ request: MachineV2Request,
        configuration: ProcessConfiguration
    ) async throws -> [MachineV2Event] {
        try await send(SecureMachineV2Request(envelope: request), configuration: configuration)
    }

    func send(
        _ request: SecureMachineV2Request,
        configuration: ProcessConfiguration
    ) async throws -> [MachineV2Event] {
        defer { request.discardSecrets() }
        if request.envelope.operation.requiresToken {
            try await acquireTokenOperationPermit()
            do {
                defer { releaseTokenOperationPermit() }
                return try await sendNow(request, configuration: configuration)
            }
        }
        return try await sendNow(request, configuration: configuration)
    }

    func stop() {
        guard let activeProcess else { return }
        self.activeProcess = nil
        activeProcess.outputReader.cancel()
        activeProcess.error.readabilityHandler = nil
        activeProcess.process.terminate()
        finishPending(with: .cancelled)
    }

    private func sendNow(
        _ request: SecureMachineV2Request,
        configuration: ProcessConfiguration
    ) async throws -> [MachineV2Event] {
        guard request.envelope.protocolVersion == 2,
              !request.envelope.requestID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MachineSessionProcessFailure.malformedOutput
        }
        try startIfNeeded(configuration: configuration)
        guard let activeProcess else {
            throw MachineSessionProcessFailure.launchFailed
        }
        guard pendingRequests[request.envelope.requestID] == nil else {
            throw MachineSessionProcessFailure.malformedOutput
        }

        var encoded = MachineV2RequestEncoder.encode(request)
        defer { encoded.resetBytes(in: encoded.startIndex..<encoded.endIndex) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingRequests[request.envelope.requestID] = PendingRequest(events: [], continuation: continuation)
                do {
                    try activeProcess.input.write(contentsOf: encoded)
                    try activeProcess.input.write(contentsOf: Data([10]))
                } catch {
                    // The helper may have exited during this write. Never replay a request.
                    failProcess(processID: activeProcess.id, failure: .requestFailed(code: "HELPER_INPUT_CLOSED"))
                }
            }
        } onCancel: {
            Task { await self.cancelRequest(id: request.envelope.requestID) }
        }
    }

    private func startIfNeeded(configuration: ProcessConfiguration) throws {
        if let current = activeProcess {
            guard !current.process.isRunning else { return }
            // A completed request can be followed by another before stdout finishes draining.
            let status = current.process.terminationStatus
            guard pendingRequests.isEmpty else { throw MachineSessionProcessFailure.helperExited(status: status) }
            processExited(id: current.id, status: status)
        }
        let process = Process()
        let input = Pipe()
        // A pipe closed between the liveness check and the write must not signal the app.
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw MachineSessionProcessFailure.launchFailed
        }
        let output = Pipe()
        let stderr = Pipe()
        let id = UUID()
        process.executableURL = configuration.executableURL
        process.arguments = ["--cli", "--machine-readable", "--protocol-version", "2"]
        process.environment = configuration.environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = stderr
        // A task per read can reorder pipe fragments. Drain one ordered stream per helper.
        let (chunks, outputEvents) = AsyncStream<Data>.makeStream()
        CLIProcessRunner.readChunks(from: output.fileHandleForReading, into: outputEvents)
        let reader = Task { [weak self] in
            for await chunk in chunks {
                guard let self, !Task.isCancelled else { return }
                await self.consumeOutput(chunk, processID: id)
            }
        }
        process.terminationHandler = { [weak self] terminatedProcess in
            Task {
                // EOF can be delayed indefinitely by a descendant inheriting stdout.
                // Bound the wait for new bytes, but always deliver the chunks already queued.
                let deadline = Task {
                    try await Task.sleep(for: .milliseconds(250))
                    outputEvents.finish()
                }
                await reader.value
                deadline.cancel()
                await self?.processExited(id: id, status: terminatedProcess.terminationStatus)
            }
        }

        activeProcess = ActiveProcess(
            id: id,
            process: process,
            input: input.fileHandleForWriting,
            outputReader: reader,
            error: stderr.fileHandleForReading
        )
        beginReadingErrors(stderr.fileHandleForReading)
        do {
            try process.run()
        } catch {
            activeProcess = nil
            reader.cancel()
            stderr.fileHandleForReading.readabilityHandler = nil
            throw MachineSessionProcessFailure.launchFailed
        }
    }

    private func beginReadingErrors(_ error: FileHandle) {
        let lines = HelperErrorLog()
        error.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                lines.flush()
                return
            }
            lines.append(data)
        }
    }

    private func consumeOutput(_ data: Data, processID: UUID) {
        guard activeProcess?.id == processID else { return }
        // A preview can be many MiB on one line. Search only the new bytes and mutate
        // the stored partial line in place so every read does not copy its entire prefix.
        var remaining = data
        while let newline = remaining.firstIndex(of: 10) {
            activeProcess?.outputBuffer.append(remaining[..<newline])
            guard let line = activeProcess?.outputBuffer, !line.isEmpty else {
                failProcess(processID: processID, failure: .malformedOutput)
                return
            }
            activeProcess?.outputBuffer = Data()
            remaining = remaining[remaining.index(after: newline)...]
            do {
                let event = try MachineV2ProtocolDecoder.decode(line)
                route(event, processID: processID)
                guard activeProcess?.id == processID else { return }
            } catch {
                failProcess(processID: processID, failure: .malformedOutput)
                return
            }
        }
        activeProcess?.outputBuffer.append(remaining)
    }

    private func route(_ event: MachineV2Event, processID: UUID) {
        guard activeProcess?.id == processID else { return }
        if cancelledRequestIDs.contains(event.requestID) {
            if event.type.isTerminal {
                cancelledRequestIDs.remove(event.requestID)
            }
            return
        }
        guard var pending = pendingRequests[event.requestID] else {
            failProcess(processID: processID, failure: .malformedOutput)
            return
        }
        pending.events.append(event)
        guard event.type.isTerminal else {
            pendingRequests[event.requestID] = pending
            return
        }
        pendingRequests.removeValue(forKey: event.requestID)
        if event.type == .requestCompleted {
            pending.continuation.resume(returning: pending.events)
        } else {
            let code: String
            if case .string(let value)? = event.payload["code"] {
                code = value
            } else {
                code = "INTERNAL_ERROR"
            }
            pending.continuation.resume(throwing: MachineSessionProcessFailure.requestFailed(code: code))
        }
    }

    private func processExited(id: UUID, status: Int32) {
        guard let activeProcess, activeProcess.id == id else { return }
        activeProcess.outputReader.cancel()
        activeProcess.error.readabilityHandler = nil
        self.activeProcess = nil
        finishPending(with: .helperExited(status: status))
    }

    private func failProcess(processID: UUID, failure: MachineSessionProcessFailure) {
        guard let activeProcess, activeProcess.id == processID else { return }
        self.activeProcess = nil
        activeProcess.outputReader.cancel()
        activeProcess.error.readabilityHandler = nil
        activeProcess.process.terminate()
        finishPending(with: failure)
    }

    private func cancelRequest(id: String) {
        guard let pending = pendingRequests.removeValue(forKey: id) else { return }
        cancelledRequestIDs.insert(id)
        pending.continuation.resume(throwing: MachineSessionProcessFailure.cancelled)
    }

    /// Ends every request of the current helper process; a new process never emits events
    /// for a request cancelled on the old one.
    private func finishPending(with failure: MachineSessionProcessFailure) {
        let pending = pendingRequests
        pendingRequests.removeAll()
        cancelledRequestIDs.removeAll()
        for request in pending.values {
            request.continuation.resume(throwing: failure)
        }
    }

    private func acquireTokenOperationPermit() async throws {
        guard tokenOperationHeld else {
            tokenOperationHeld = true
            return
        }
        try await withCheckedThrowingContinuation { continuation in
            tokenOperationWaiters.append(continuation)
        }
    }

    private func releaseTokenOperationPermit() {
        guard !tokenOperationWaiters.isEmpty else {
            tokenOperationHeld = false
            return
        }
        tokenOperationWaiters.removeFirst().resume()
    }
}
