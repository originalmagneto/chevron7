// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// The signature dictionaries of a PDF, found in its bytes: each signature's or document
/// timestamp's `/SubFilter`, claimed `/M` time, CMS content and covered length. A reading for
/// Quick Look only; it checks nothing and never rewrites the file. Bounded so a large or
/// hostile file cannot keep it busy.
public struct PDFSignatureScan: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case signature
            case documentTimestamp
        }

        public var kind: Kind
        public var subFilter: String?
        /// The dictionary's `/M`, as written by the signing application.
        public var claimedTime: Date?
        public var cms: CMSSignatureSummary?
        /// The timestamp token of a document timestamp.
        public var documentTimestamp: CMSSignatureSummary.Timestamp?
        /// End of the `/ByteRange`: the length of the revision the entry covers.
        public var signedLength: Int?
    }

    public var entries: [Entry]
    /// Offset of the last `/DSS` (validation data added after signing), if any.
    public var lastDSSOffset: Int?

    public var signatures: [Entry] { entries.filter { $0.kind == .signature } }
    public var documentTimestamps: [Entry] { entries.filter { $0.kind == .documentTimestamp } }

    /// The most entries read from one file.
    public static let maximumEntries = 40
    /// How far around a `/ByteRange` the enclosing object is looked for.
    static let window = 512 * 1024

    public init(pdf data: Data) {
        var entries: [Entry] = []
        var seenRanges: Set<String> = []
        var searchStart = data.startIndex
        let marker = Data("/ByteRange".utf8)
        while entries.count < Self.maximumEntries,
              let hit = data.range(of: marker, in: searchStart..<data.endIndex) {
            searchStart = hit.upperBound
            let lower = Self.objectStart(in: data, before: hit.lowerBound)
            let upper = Self.objectEnd(in: data, after: hit.upperBound)
            guard let text = String(data: data[lower..<upper], encoding: .isoLatin1),
                  let entry = Self.entry(dictionary: text, seenRanges: &seenRanges) else { continue }
            entries.append(entry)
        }
        self.entries = entries
        lastDSSOffset = Self.lastDSS(in: data)
    }

    /// The PAdES baseline level the structure suggests for a signature: B, T (signature
    /// timestamp), LT (validation data added later) or LTA (and a later document timestamp).
    public func level(of entry: Entry) -> String {
        guard entry.cms?.timestamp != nil else { return "B" }
        let end = entry.signedLength ?? 0
        guard let dss = lastDSSOffset, dss > end else { return "T" }
        let archived = documentTimestamps.contains { ($0.signedLength ?? 0) > end }
        return archived ? "LTA" : "LT"
    }

    // MARK: - Reading one dictionary

    private static func entry(dictionary text: String, seenRanges: inout Set<String>) -> Entry? {
        guard let byteRange = firstMatch(#"/ByteRange\s*\[\s*(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s*\]"#, in: text, groups: 4)
        else { return nil }
        let key = byteRange.joined(separator: " ")
        guard seenRanges.insert(key).inserted else { return nil }
        let numbers = byteRange.compactMap { Int($0.prefix(15)) }
        let signedLength = numbers.count == 4 ? numbers[2].addingReportingOverflow(numbers[3]) : nil

        let subFilter = firstMatch(#"/SubFilter\s*/([A-Za-z0-9.#_-]+)"#, in: text, groups: 1)?.first
        let isTimestamp = firstMatch(#"/Type\s*/(DocTimeStamp)\b"#, in: text, groups: 1) != nil
            || subFilter == "ETSI.RFC3161"
        let claimedTime = firstMatch(#"/M\s*\((D:[^)]{4,40})\)"#, in: text, groups: 1)?.first.flatMap(pdfDate)
        let contents = firstMatch(#"/Contents\s*<([0-9A-Fa-f\s]{2,})>"#, in: text, groups: 1)?.first
            .flatMap(Self.hexData)
        var entry = Entry(kind: isTimestamp ? .documentTimestamp : .signature, subFilter: subFilter,
                          claimedTime: claimedTime, cms: nil, documentTimestamp: nil,
                          signedLength: signedLength.flatMap { $0.overflow ? nil : $0.partialValue })
        if let contents {
            if isTimestamp {
                entry.documentTimestamp = CMSSignatureSummary.timestampToken(contents)
            } else {
                entry.cms = CMSSignatureSummary(der: contents)
            }
        }
        return entry
    }

    private static func firstMatch(_ pattern: String, in text: String, groups: Int) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > groups else { return nil }
        return (1...groups).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }

    /// Hex of a `/Contents` string; the zero padding after the DER is harmless.
    static func hexData(_ hex: String) -> Data? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.utf8.count / 2)
        var high: UInt8?
        for unit in hex.utf8 {
            let value: UInt8
            switch unit {
            case 0x30...0x39: value = unit - 0x30
            case 0x41...0x46: value = unit - 0x41 + 10
            case 0x61...0x66: value = unit - 0x61 + 10
            default: continue
            }
            if let first = high {
                bytes.append(first << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
        return bytes.isEmpty ? nil : Data(bytes)
    }

    /// A PDF date, "D:YYYYMMDDHHmmSSOHH'mm'", with any of its tail left out.
    static func pdfDate(_ text: String) -> Date? {
        let digits = Array(text.dropFirst(2))
        func number(_ from: Int, _ length: Int, default fallback: Int) -> Int? {
            guard from + length <= digits.count else { return fallback }
            return Int(String(digits[from..<(from + length)]))
        }
        guard let year = number(0, 4, default: -1), year > 0,
              let month = number(4, 2, default: 1), let day = number(6, 2, default: 1),
              let hour = number(8, 2, default: 0), let minute = number(10, 2, default: 0),
              let second = number(12, 2, default: 0) else { return nil }
        var offset = 0
        if digits.count > 14 {
            let sign = digits[14]
            let rest = String(digits[15...]).filter(\.isNumber)
            if sign == "+" || sign == "-", rest.count >= 2 {
                let hours = Int(rest.prefix(2)) ?? 0
                let minutes = rest.count >= 4 ? Int(rest.dropFirst(2).prefix(2)) ?? 0 : 0
                offset = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
            }
        }
        var components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        components.timeZone = TimeZone(secondsFromGMT: offset)
        return Calendar(identifier: .gregorian).date(from: components)
    }

    // MARK: - Locating objects

    private static func objectStart(in data: Data, before index: Data.Index) -> Data.Index {
        let floor = max(data.startIndex, index - window)
        guard let hit = data.range(of: Data(" obj".utf8), options: .backwards, in: floor..<index) else { return floor }
        return hit.lowerBound
    }

    private static func objectEnd(in data: Data, after index: Data.Index) -> Data.Index {
        let ceiling = min(data.endIndex, index + window)
        return data.range(of: Data("endobj".utf8), in: index..<ceiling)?.upperBound ?? ceiling
    }

    private static func lastDSS(in data: Data) -> Int? {
        let marker = Data("/DSS".utf8)
        guard let hit = data.range(of: marker, options: .backwards) else { return nil }
        return hit.lowerBound - data.startIndex
    }
}
