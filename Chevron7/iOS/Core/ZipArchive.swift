import Compression
import Foundation
import zlib

/// A bounded, read-only ZIP reader for files from mail and the web. Nothing is written to disk.
/// Declared sizes are checked against the limits before anything is inflated, and the local headers
/// must agree with the central directory, so two readers cannot see two different documents.
struct ZipArchive: Sendable {
    enum Failure: Error { case invalid, unsupported, tooLarge }
    struct Entry: Sendable {
        let name: String
        let data: Data
    }

    static let maxEntries = 256
    static let maxTotal = 64 * 1024 * 1024
    let entries: [Entry]

    init(_ source: Data) throws {
        let bytes = [UInt8](source)
        func field(_ offset: Int, _ size: Int) throws -> Int {
            guard offset >= 0, offset <= bytes.count - size else { throw Failure.invalid }
            return (0..<size).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
        }
        func slice(_ offset: Int, _ size: Int) throws -> ArraySlice<UInt8> {
            guard offset >= 0, size >= 0, offset <= bytes.count, size <= bytes.count - offset else { throw Failure.invalid }
            return bytes[offset..<(offset + size)]
        }

        guard bytes.count >= 22 else { throw Failure.invalid }
        // The trailer must end exactly at the end of the file, after its own comment.
        guard let trailer = stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 65535), by: -1).first(where: {
            bytes[$0] == 0x50 && (try? field($0, 4)) == 0x0605_4b50 && (try? field($0 + 20, 2)) == bytes.count - $0 - 22
        }) else { throw Failure.invalid }
        let count = try field(trailer + 10, 2), size = try field(trailer + 12, 4)
        let start = try field(trailer + 16, 4)
        guard count != 0xffff, start != 0xffff_ffff, try field(trailer + 4, 4) == 0 else { throw Failure.unsupported }
        guard try field(trailer + 8, 2) == count, start + size == trailer else { throw Failure.invalid }
        guard count <= Self.maxEntries else { throw Failure.tooLarge }

        var result: [Entry] = [], names = Set<String>(), used: [Range<Int>] = []
        var cursor = start, total = 0
        for _ in 0..<count {
            guard try field(cursor, 4) == 0x0201_4b50 else { throw Failure.invalid }
            let flags = try field(cursor + 8, 2), method = try field(cursor + 10, 2)
            let crc = try field(cursor + 16, 4)
            let packed = try field(cursor + 20, 4), length = try field(cursor + 24, 4)
            let nameSize = try field(cursor + 28, 2), local = try field(cursor + 42, 4)
            let rawName = try slice(cursor + 46, nameSize)
            cursor += try 46 + nameSize + field(cursor + 30, 2) + field(cursor + 32, 2)
            guard cursor <= trailer else { throw Failure.invalid }
            guard flags & 0x2041 == 0, method == 0 || method == 8,
                  ![packed, length, local].contains(0xffff_ffff) else { throw Failure.unsupported }

            guard try field(local, 4) == 0x0403_4b50, try field(local + 8, 2) == method,
                  try field(local + 6, 2) & 0x2041 == 0, try field(local + 26, 2) == nameSize,
                  try slice(local + 30, nameSize) == rawName else { throw Failure.invalid }
            let content = try local + 30 + nameSize + field(local + 28, 2)
            let payload = try slice(content, packed)
            guard content + packed <= start else { throw Failure.invalid }
            used.append(local..<(content + packed))

            let name = try Self.checked(rawName)
            guard names.insert(name).inserted else { throw Failure.invalid }
            if name.hasSuffix("/") {
                guard length == 0 else { throw Failure.invalid }
                continue
            }
            total += length
            guard total <= Self.maxTotal else { throw Failure.tooLarge }
            let data = method == 0 ? Data(payload) : try Self.inflate(payload, length)
            guard data.count == length, Self.checksum(data) == crc else { throw Failure.invalid }
            result.append(Entry(name: name, data: data))
        }
        guard cursor == trailer else { throw Failure.invalid }
        used.sort { $0.lowerBound < $1.lowerBound }
        guard zip(used, used.dropFirst()).allSatisfy({ $0.upperBound <= $1.lowerBound }) else { throw Failure.invalid }
        entries = result
    }

    private static func checked(_ raw: ArraySlice<UInt8>) throws -> String {
        guard let name = String(data: Data(raw), encoding: .utf8) else { throw Failure.unsupported }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.isEmpty, name.utf8.count <= 512, !name.hasPrefix("/"), !name.contains("\\"),
              !parts.contains(".."), !parts.contains("."), !parts.dropLast().contains(""),
              !name.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
              }) else { throw Failure.invalid }
        return name
    }

    /// One spare byte reveals a stream longer than it claims to be.
    private static func inflate(_ packed: ArraySlice<UInt8>, _ length: Int) throws -> Data {
        var output = Data(count: length + 1)
        let written = output.withUnsafeMutableBytes { target in
            packed.withUnsafeBufferPointer { source in
                guard let from = source.baseAddress, let to = target.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(to, length + 1, from, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == length else { throw Failure.invalid }
        return output.prefix(length)
    }

    static func checksum(_ data: Data) -> Int {
        data.withUnsafeBytes { Int(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(data.count))) }
    }
}
