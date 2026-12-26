// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Darwin
import Foundation
import os

/// Confined to its runner's actor. Never hold that actor in a blocking write. A full
/// pipe resumes on a readiness notification, with each JSON line kept in FIFO order.
final class HelperRequestPipe {
    private final class Line {
        let id: String
        var bytes: Data
        var offset = 0
        var deadline: Task<Void, Never>?

        init(id: String, data: consuming Data) {
            self.id = id
            bytes = data
        }

        deinit {
            deadline?.cancel()
            bytes.resetBytes(in: bytes.startIndex..<bytes.endIndex)
        }
    }

    private let handle: FileHandle
    private let writable: @Sendable () -> Void
    private var lines: [Line] = []
    private var waiting = false
    private var closed = false

    init?(_ handle: FileHandle, writable: @escaping @Sendable () -> Void) {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
              fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
        self.handle = handle
        self.writable = writable
    }

    var isEmpty: Bool { lines.isEmpty }
    var queuedIDs: [String] { lines.map(\.id) }

    func send(_ data: consuming Data, id: String, timeout: Duration? = nil,
              canDispatch: @Sendable () -> Bool = { true },
              onTimeout: @escaping @Sendable () -> Void = {}) throws {
        let line = Line(id: id, data: data)
        // Launch and encoding can take time. Check again before any bytes enter the pipe.
        guard !Task.isCancelled, canDispatch() else { throw CancellationError() }
        lines.append(line)
        if !waiting { try drain() }
        if let timeout, !lines.isEmpty {
            line.deadline = Task {
                do { try await Task.sleep(for: timeout) } catch { return }
                onTimeout()
            }
        }
    }

    func drain() throws {
        guard !closed else { return }
        if waiting {
            handle.writeabilityHandler = nil
            waiting = false
        }
        let fd = handle.fileDescriptor
        while let line = lines.first {
            let count: Int
            guard let lastByte = line.bytes.last else { throw CLIProcessFailure.inputClosed }
            if line.offset == line.bytes.count - 1 {
                // Java accepts a final line at EOF. Write the closing brace and LF atomically
                // so withdrawing a partial line can never deliver complete JSON on close.
                var end = (lastByte, UInt8(10))
                count = withUnsafeBytes(of: &end) { Darwin.write(fd, $0.baseAddress!, $0.count) }
            } else {
                count = line.bytes.withUnsafeBytes { bytes in
                    Darwin.write(fd, bytes.baseAddress! + line.offset, bytes.count - line.offset - 1)
                }
            }
            if count > 0 {
                line.offset += count
                if line.offset > line.bytes.count { lines.removeFirst() }
            } else if count < 0 && errno == EINTR {
                continue
            } else if count < 0 && errno == EAGAIN {
                waiting = true
                // Only the owning actor changes the handler or closes the descriptor.
                // Coalesce notifications until that actor gets a chance to drain again.
                let notified = OSAllocatedUnfairLock(initialState: false)
                handle.writeabilityHandler = { [writable] _ in
                    let first = notified.withLock { sent in
                        defer { sent = true }
                        return !sent
                    }
                    if first { writable() }
                }
                return
            } else {
                throw CLIProcessFailure.inputClosed
            }
        }
    }

    enum Delivery { case unsent, partial, sent }

    /// An incomplete line must never be followed by a different request on this pipe.
    func withdraw(_ id: String) -> Delivery {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return .sent }
        return lines.remove(at: index).offset == 0 ? .unsent : .partial
    }

    func close() {
        guard !closed else { return }
        closed = true
        handle.writeabilityHandler = nil
        try? handle.close()
        lines.removeAll()
    }
}
