import CoreGraphics
import CryptoKit
import Foundation

/// A frozen incremental revision for one new invisible detached signature.
/// The parser accepts ordinary static PDFs. Never render or rewrite the input
/// to make an unsupported PDF pass. CMS validation belongs to the signing plan.
struct LocalPDF: Sendable {
    enum Failure: LocalizedError {
        case invalid, protected, signedOrForm, active, tooLarge, envelope, changed

        var errorDescription: String? {
            switch self {
            case .invalid: "Štruktúru PDF sa nepodarilo bezpečne načítať."
            case .protected: "Zamknuté a šifrované PDF nie je možné podpísať."
            case .signedOrForm: "PDF obsahuje podpis, formulár alebo obmedzenia. Použite Chevron7 na Macu."
            case .active: "PDF obsahuje aktívny obsah, prílohy alebo vrstvy, ktoré táto verzia nepodporuje."
            case .tooLarge: "PDF je príliš veľké alebo zložité. Limit je 32 MB a 1 000 strán."
            case .envelope: "Podpis nemá podporovanú veľkosť alebo formát."
            case .changed: "Podpísané PDF sa nezhoduje s pripraveným dokumentom."
            }
        }
    }

    private static let capacity = Int(C7PDFCapacity)
    private static let hex = Array("0123456789ABCDEF".utf8)
    let prepared: Data
    let previousSignatureCount: Int
    private let gap: Range<Int>

    var digest: Data {
        var hash = SHA256()
        hash.update(data: prepared.prefix(gap.lowerBound))
        hash.update(data: prepared.suffix(from: gap.upperBound))
        return Data(hash.finalize())
    }

    init(source: Data, allowAdditionalSignature: Bool = false) throws {
        try self.init(source: source, utc: Self.clock().string(from: Date()),
                      allowAdditionalSignature: allowAdditionalSignature)
    }

    /// Reading signature metadata does not grant permission to modify a file.
    static func checkInspectionSafety(_ source: Data) throws {
        _ = try revision(source, utc: "00000000000000", ink: nil, mode: C7PDFInspect)
    }

    private static func clock() -> DateFormatter {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.calendar = Calendar(identifier: .gregorian)
        clock.timeZone = TimeZone(secondsFromGMT: 0)
        clock.dateFormat = "yyyyMMddHHmmss"
        clock.isLenient = false
        return clock
    }

    private init(source: Data, utc: String, allowAdditionalSignature: Bool) throws {
        let mode = allowAdditionalSignature ? C7PDFMayAppend : C7PDFSingle
        let (bytes, offset, priorCount) = try Self.revision(source, utc: utc, ink: nil, mode: mode)
        previousSignatureCount = priorCount
        guard offset >= 0, offset + Self.capacity * 2 + 2 <= bytes.count - source.count else { throw Failure.invalid }
        let start = source.count + offset
        gap = start..<(start + Self.capacity * 2 + 2)
        guard let original = Self.open(source), let revision = Self.open(bytes),
              original.numberOfPages == revision.numberOfPages,
              Self.fieldCount(original) == priorCount,
              Self.fieldCount(revision) == priorCount + 1 else { throw Failure.invalid }
        prepared = bytes
    }

    private static func fieldCount(_ document: CGPDFDocument) -> Int? {
        guard let catalog = document.catalog else { return nil }
        guard CGPDFDictionaryGetObject(catalog, "AcroForm", nil) else { return 0 }
        var form: CGPDFDictionaryRef?
        var fields: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return nil }
        return CGPDFArrayGetCount(fields)
    }

    // The preview uses Apple's PDF reader. It must see the same page tree,
    // and it must resolve the new revision instead of recovering the original.
    private static func open(_ data: Data) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider), !document.isEncrypted,
              (1...1000).contains(document.numberOfPages) else { return nil }
        return document
    }

    /// The footer is a hint, never a trusted input. Rebuild the incremental
    /// update and compare every byte, including the xref, time and ByteRange.
    init(restoring prepared: Data) throws {
        try self.init(rebuilding: prepared)
        guard self.prepared == prepared else { throw Failure.changed }
    }

    /// Recovery only. The caller must reverify the CMS over this exact plan.
    init(recovering signed: Data) throws {
        try self.init(rebuilding: signed)
        _ = try extract(from: signed)
    }

    /// Also bind an incoming signed revision to the exact snapshot sent by the Mac.
    /// Earlier approvals stay inside that prefix. Their integrity is the caller's check.
    static func returnedRevision(_ signed: Data, for original: Data) throws -> (digest: Data, cms: Data) {
        let revision = try LocalPDF(rebuilding: signed, matching: original)
        return (revision.digest, try revision.extract(from: signed))
    }

    private init(rebuilding data: Data, matching original: Data? = nil) throws {
        guard data.count <= 34 * 1024 * 1024 else { throw Failure.tooLarge }
        let lines = String(decoding: data.suffix(160), as: UTF8.self).components(separatedBy: "\n")
        guard lines.count >= 5 else { throw Failure.changed }
        let mark = lines[lines.count - 5].split(separator: " ")
        guard mark.count == 3, let size = Int(mark[1]),
              size > 0, size < data.count, mark[2].count == 14 else { throw Failure.changed }
        let additional = mark[0] == "%Chevron7-2"
        guard additional || mark[0] == "%Chevron7-1" else { throw Failure.changed }
        if let original {
            guard size == original.count, data.starts(with: original) else { throw Failure.changed }
        }
        let clock = Self.clock()
        let utc = String(mark[2])
        guard let date = clock.date(from: utc), clock.string(from: date) == utc else { throw Failure.changed }
        try self.init(source: Data(data.prefix(size)), utc: utc, allowAdditionalSignature: additional)
        guard additional == (previousSignatureCount > 0) else { throw Failure.changed }
    }

    func embed(_ cms: Data) throws -> Data {
        guard cms.count <= Self.capacity, try Self.envelopeLength(cms) == cms.count else {
            throw Failure.envelope
        }
        var encoded = Data(capacity: cms.count * 2)
        for byte in cms {
            encoded.append(Self.hex[Int(byte >> 4)])
            encoded.append(Self.hex[Int(byte & 15)])
        }
        let first = gap.lowerBound + 1
        var result = prepared
        result.replaceSubrange(first..<(first + encoded.count), with: encoded)
        return result
    }

    func extract(from signed: Data) throws -> Data {
        let first = gap.lowerBound + 1
        let tail = prepared.count - gap.upperBound + 1
        guard signed.count == prepared.count, signed.prefix(first) == prepared.prefix(first),
              signed.suffix(tail) == prepared.suffix(tail) else { throw Failure.changed }
        func digit(_ b: UInt8) throws -> UInt8 {
            switch b {
            case 48...57: b - 48
            case 65...70: b - 55
            default: throw Failure.envelope
            }
        }
        var envelope = Data(capacity: Self.capacity)
        var bytes = signed.dropFirst(first).dropLast(tail).makeIterator()
        while let a = bytes.next(), let b = bytes.next() {
            try envelope.append((digit(a) << 4) | digit(b))
        }
        let length = try Self.envelopeLength(envelope)
        guard envelope.dropFirst(length).allSatisfy({ $0 == 0 }) else { throw Failure.envelope }
        return Data(envelope.prefix(length))
    }

    // Only the canonical DER outer SEQUENCE length and padding are checked here.
    private static func envelopeLength(_ data: Data) throws -> Int {
        let bytes = Array(data.prefix(4))
        guard bytes.count >= 2, bytes[0] == 0x30 else { throw Failure.envelope }
        let count: Int
        switch bytes[1] {
        case 1...127: count = 2 + Int(bytes[1])
        case 0x81 where bytes.count >= 3 && bytes[2] >= 128: count = 3 + Int(bytes[2])
        case 0x82 where bytes.count == 4 && bytes[2] != 0: count = 4 + 256 * Int(bytes[2]) + Int(bytes[3])
        default: throw Failure.envelope
        }
        guard count <= data.count else { throw Failure.envelope }
        return count
    }
}

extension LocalPDF {
    private static func revision(_ source: Data, utc: String, ink: UnsafePointer<C7Ink>?,
                                 mode: Int = C7PDFSingle) throws -> (Data, Int, Int) {
        guard !source.isEmpty else { throw Failure.invalid }
        var suffix: UnsafeMutablePointer<UInt8>?
        var count = 0
        var offset = 0, priorCount = 0, pageCount = 0
        let status = source.withUnsafeBytes { bytes in
            C7PreparePDF(bytes.bindMemory(to: UInt8.self).baseAddress, source.count,
                         utc, ink, Int32(mode), &suffix, &count, &offset, &priorCount, &pageCount)
        }
        guard status == C7PDFSuccess else {
            switch Int(status) {
            case C7PDFProtected: throw Failure.protected
            case C7PDFSignedOrForm: throw Failure.signedOrForm
            case C7PDFActive: throw Failure.active
            case C7PDFLimit: throw Failure.tooLarge
            default: throw Failure.invalid
            }
        }
        defer { free(suffix) }
        guard open(source)?.numberOfPages == pageCount else { throw Failure.invalid }
        if mode == C7PDFInspect { return (source, 0, 0) }
        guard let suffix else { throw Failure.invalid }
        var bytes = Data(source)
        bytes.append(suffix, count: count)
        return (bytes, offset, priorCount)
    }
}

/// Coordinates are relative to the displayed crop box, with the origin at top left.
struct InkPlacement: Sendable {
    var page = 1
    var x: CGFloat = 0.79
    var y: CGFloat = 0.90
    var width: CGFloat = 0.26
    var radians: CGFloat = 0

    static func size(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    mutating func fit(in size: CGSize, ratio: CGFloat) {
        let c = abs(cos(radians)), s = abs(sin(radians))
        let dx = c + s * ratio, dy = (s + c * ratio) * size.width / size.height
        width = min(max(width, 0.055), 0.99 / max(dx, dy))
        x = min(max(x, width * dx / 2), 1 - width * dx / 2)
        y = min(max(y, width * dy / 2), 1 - width * dy / 2)
    }
}

extension LocalPDF {
    static func applyingInk(to source: Data, placement: InkPlacement, alpha: Data,
                            width: Int, height: Int, red: UInt8 = 0, green: UInt8 = 0,
                            blue: UInt8 = 0) throws -> Data {
        guard (1...1024).contains(width), (1...1024).contains(height), alpha.count == width * height,
              placement.page > 0, let doc = open(source), placement.page <= doc.numberOfPages,
              let page = doc.page(at: placement.page) else { throw Failure.invalid }
        let size = InkPlacement.size(of: page)
        guard size.width > 0, size.height > 0 else { throw Failure.invalid }
        let inverse = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                               rotate: 0, preserveAspectRatio: true).inverted()
        var p = placement
        let ratio = CGFloat(height) / CGFloat(width)
        p.fit(in: size, ratio: ratio)
        let w = p.width * size.width, h = ratio * w
        let center = CGPoint(x: size.width * p.x, y: size.height * (1 - p.y))
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: -p.radians).translatedBy(x: -w / 2, y: -h / 2)
            .scaledBy(x: w, y: h).concatenating(inverse)
        let (result, _, _) = try alpha.withUnsafeBytes { bytes in
            var ink = C7Ink(page: p.page - 1, width: width, height: height, count: alpha.count,
                            alpha: bytes.bindMemory(to: UInt8.self).baseAddress,
                            a: transform.a, b: transform.b, c: transform.c, d: transform.d,
                            x: transform.tx, y: transform.ty, red: red, green: green, blue: blue)
            return try revision(source, utc: "00000000000000", ink: &ink)
        }
        guard open(result)?.numberOfPages == doc.numberOfPages else { throw Failure.invalid }
        _ = try LocalPDF(source: result)
        return result
    }
}
