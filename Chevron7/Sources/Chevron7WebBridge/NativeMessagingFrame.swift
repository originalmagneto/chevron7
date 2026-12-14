// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// Chromium native messaging framing: a 32-bit length in native byte order
/// followed by that many bytes of UTF-8 JSON, on the host's stdin and stdout.
///
/// Chrome refuses any single message from the host above 1 MB and ends the port,
/// while a signed container easily exceeds that. A reply that does not fit goes
/// out as numbered `chunk` frames over a port (`runtime.connectNative`); the
/// extension joins them and parses the whole. `sign-result` consumes the app's
/// job, so a reply that is too large cannot be fetched again: chunking is the only
/// way to keep single delivery.
public enum NativeMessagingFrame {
    /// Chrome's limit for one message from the host.
    public static let maximumOutgoingBytes = 1024 * 1024
    /// Largest request the host reads. Chrome allows 64 MiB towards the host; the
    /// app takes documents up to ``WebSigningBridge/maximumPayloadBytes``, and the
    /// rest covers the JSON around the base64 content.
    public static let maximumIncomingBytes = WebSigningBridge.maximumPayloadBytes + 4 * 1024 * 1024
    /// Characters of the serialized reply in one chunk. JSON escaping can grow a
    /// character to six bytes (`\u0001`), so 128 Ki characters stay under 1 MB.
    public static let chunkCharacters = 128 * 1024

    public enum FrameError: Error, Equatable {
        case truncatedLength
        case tooLarge(Int)
        case truncatedBody
        case notAnObject
    }

    /// The length prefix for `count` bytes.
    public static func header(count: Int) -> Data {
        withUnsafeBytes(of: UInt32(count).littleEndian) { Data($0) }
    }

    /// Reads the length prefix. Chrome writes native byte order, little endian on every Mac it runs on.
    public static func length(fromHeader header: Data) throws -> Int {
        guard header.count == 4 else { throw FrameError.truncatedLength }
        let value = header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        let length = Int(value)
        guard length <= maximumIncomingBytes else { throw FrameError.tooLarge(length) }
        return length
    }

    /// Decodes one message body into a JSON object.
    public static func decode(_ body: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw FrameError.notAnObject
        }
        return object
    }

    /// The frames that carry `reply`: one when it fits, numbered chunks otherwise.
    public static func frames(for reply: [String: Any]) throws -> [Data] {
        let body = try JSONSerialization.data(withJSONObject: reply)
        if body.count <= maximumOutgoingBytes {
            return [header(count: body.count) + body]
        }
        let text = String(decoding: body, as: UTF8.self)
        var parts: [Substring] = []
        var start = text.startIndex
        while start < text.endIndex {
            let end = text.index(start, offsetBy: chunkCharacters, limitedBy: text.endIndex) ?? text.endIndex
            parts.append(text[start..<end])
            start = end
        }
        return try parts.enumerated().map { index, part in
            let chunk = try JSONSerialization.data(withJSONObject: [
                "chunk": String(part), "index": index, "count": parts.count
            ] as [String: Any])
            guard chunk.count <= maximumOutgoingBytes else { throw FrameError.tooLarge(chunk.count) }
            return header(count: chunk.count) + chunk
        }
    }
}
