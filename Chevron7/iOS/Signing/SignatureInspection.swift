import CoreGraphics
import CryptoKit
import Foundation
import Security

/// Local inspection only. No trust store changes, certificate fetching or qualification decisions.
struct SignatureInspection: Sendable {
    enum Integrity: Sendable { case intact, mismatch, unknown }
    struct Stamp: Sendable {
        var time: Date?
        var authority: String?
    }
    struct Entry: Sendable {
        let documentStamp: Bool
        let format: String
        var claimedTime: Date?
        var signer: String?
        var integrity = Integrity.unknown
        var stamps: [Stamp] = []
        var parsed = false
        var revisionEnd = 0
    }

    let entries: [Entry]
    var count: Int { entries.filter { !$0.documentStamp }.count }
    var canAppend: Bool {
        !entries.isEmpty && entries.allSatisfy { $0.integrity == .intact }
    }

    /// The caller runs the bounded static-content preflight before using Apple's PDF reader.
    static func read(_ data: Data) throws -> SignatureInspection {
        guard let source = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(source),
              !doc.isEncrypted, let catalog = doc.catalog else { throw LocalPDF.Failure.invalid }
        var form: CGPDFDictionaryRef?
        var fields: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else {
            return SignatureInspection(entries: [])
        }
        var items: [Entry] = []
        var visited = Set<CGPDFDictionaryRef>()
        var budget = 2048
        func walk(_ children: CGPDFArrayRef, signature: Bool, level: Int) throws {
            let count = CGPDFArrayGetCount(children)
            guard level < 32, count <= budget else { throw LocalPDF.Failure.tooLarge }
            budget -= count
            for index in 0..<count {
                var field: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(children, index, &field), let field,
                      visited.insert(field).inserted else { throw LocalPDF.Failure.invalid }
                let kind = name(field, "FT")
                let isSignature = kind == "Sig" || (kind == nil && signature)
                var value: CGPDFDictionaryRef?
                if isSignature, CGPDFDictionaryGetDictionary(field, "V", &value), let value {
                    guard items.count < 32 else { throw LocalPDF.Failure.tooLarge }
                    items.append(inspect(value, in: data))
                }
                var kids: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(field, "Kids", &kids), let kids {
                    try walk(kids, signature: isSignature, level: level + 1)
                }
            }
        }
        try walk(fields, signature: false, level: 0)
        return SignatureInspection(entries: items.sorted { $0.revisionEnd < $1.revisionEnd })
    }

    private static func name(_ field: CGPDFDictionaryRef, _ key: String) -> String? {
        var raw: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(field, key, &raw), let raw else { return nil }
        return String(validatingCString: raw)
    }

    private static func inspect(_ value: CGPDFDictionaryRef, in pdf: Data) -> Entry {
        let filter = name(value, "SubFilter")
        let isTime = filter == "ETSI.RFC3161" || name(value, "Type") == "DocTimeStamp"
        var item = Entry(documentStamp: isTime, format: switchFormat(filter))
        var date: CGPDFStringRef?
        if CGPDFDictionaryGetString(value, "M", &date), let date, let time = CGPDFStringCopyDate(date) {
            item.claimedTime = time as Date
        }
        var contents: CGPDFStringRef?
        guard CGPDFDictionaryGetString(value, "Contents", &contents), let contents,
              (1...262144).contains(CGPDFStringGetLength(contents)),
              let ptr = CGPDFStringGetBytePtr(contents) else { return item }
        let bytes = Data(bytes: ptr, count: CGPDFStringGetLength(contents))
        let ranges = ranges(value, pdf: pdf, contents: bytes)
        item.revisionEnd = ranges?.end ?? 0
        do {
            let cms = try InspectedCMS(bytes)
            if isTime {
                item.stamps = [try cms.stamp()]
                if let ranges, filter == "ETSI.RFC3161" {
                    item.integrity = cms.stampIntegrity(pdf.prefix(ranges.left), pdf[ranges.right..<ranges.end])
                }
            } else {
                item.signer = cms.name
                item.claimedTime = item.claimedTime ?? cms.claimedTime
                item.stamps = cms.stamps
                if let ranges, filter == "ETSI.CAdES.detached" || filter == "adbe.pkcs7.detached" {
                    item.integrity = cms.integrity(pdf.prefix(ranges.left), pdf[ranges.right..<ranges.end])
                }
            }
            item.parsed = true
        } catch { /* Keep the field visible, without inferring an absent timestamp. */ }
        return item
    }

    /// A CMS signature or a time stamp kept beside its content, as in an ASiC-E container.
    static func detached(_ bytes: Data, over content: Data, stamp: Bool) -> Entry {
        var item = Entry(documentStamp: stamp, format: stamp ? "RFC 3161" : "CAdES")
        guard let cms = try? InspectedCMS(bytes) else { return item }
        if stamp {
            guard let time = try? cms.stamp() else { return item }
            item.stamps = [time]
            item.integrity = cms.stampIntegrity(content, Data())
        } else {
            item.signer = cms.name
            item.claimedTime = cms.claimedTime
            item.stamps = cms.stamps
            item.integrity = cms.integrity(content, Data())
        }
        item.parsed = true
        return item
    }

    static func stamp(_ token: Data) -> Stamp { (try? InspectedCMS(token).stamp()) ?? .init() }

    static func name(_ certificate: SecCertificate) -> String? {
        var text: CFString?
        guard SecCertificateCopyCommonName(certificate, &text) == errSecSuccess,
              let name = text as String?, PeerCMS.normalizedName(name) != nil else { return nil }
        return name
    }

    private static func switchFormat(_ filter: String?) -> String {
        switch filter {
        case "ETSI.RFC3161": "RFC 3161"
        case "ETSI.CAdES.detached": "PAdES"
        case "adbe.pkcs7.detached": "CMS"
        default: "Iný formát"
        }
    }

    private static func ranges(_ field: CGPDFDictionaryRef, pdf: Data, contents: Data)
        -> (left: Int, right: Int, end: Int)? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(field, "ByteRange", &array), let array,
              CGPDFArrayGetCount(array) == 4 else { return nil }
        var r = [CGPDFInteger](repeating: 0, count: 4)
        for i in r.indices {
            guard CGPDFArrayGetInteger(array, i, &r[i]), r[i] >= 0, r[i] <= pdf.count else { return nil }
        }
        guard r[0] == 0, r[1] > 0, r[2] > r[1] + 1, r[2] + r[3] <= pdf.count, r[3] > 0,
              r[2] - r[1] <= 600000, pdf[r[1]] == 60, pdf[r[2] - 1] == 62 else { return nil }
        var offset = 0
        for byte in pdf[(r[1]+1)..<(r[2]-1)] {
            let digit: UInt8
            switch byte {
            case 48...57: digit = byte - 48
            case 65...70: digit = byte - 55
            case 97...102: digit = byte - 87
            case 9, 10, 12, 13, 32: continue
            default: return nil
            }
            guard offset / 2 < contents.count else { return nil }
            let expected = contents[offset / 2]
            guard digit == (offset.isMultiple(of: 2) ? expected >> 4 : expected & 15) else { return nil }
            offset += 1
        }
        guard offset == contents.count * 2 else { return nil }
        return (r[1], r[2], r[2] + r[3])
    }
}

/// A bounded detached SignerInfo reader. Match the signer by issuer and serial, never by
/// certificate order or a PDF's free-text /Name. Unsupported layouts remain unverified.
private struct InspectedCMS {
    private static let pkcs = Data([42, 134, 72, 134, 247, 13, 1])
    private static let dataOID = pkcs + [7, 1]
    private static let contentOID = pkcs + [9, 3]
    private static let digestOID = pkcs + [9, 4]
    private static let timeOID = pkcs + [9, 5]
    private static let tokenOID = pkcs + [9, 16, 2, 14]
    private static let tstOID = pkcs + [9, 16, 1, 4]
    private static let sha2 = Data([96, 134, 72, 1, 101, 3, 4, 2])
    private let content: Data
    private let certificate: SecCertificate?
    private let digestOID: Data
    private let algorithm: Data
    private let attributes: Data
    private let signed: [Data: Data]
    private let signature: Data
    private let unsigned: [Data: Data]
    private enum Failure: Error { case unsupported }

    init(_ bytes: Data) throws {
        var raw = DER(bytes)
        var envelope = DER(try raw.take(0x30))
        guard raw.bytes.allSatisfy({ $0 == 0 }), try envelope.take(6) == Self.pkcs + [7, 2]
        else { throw Failure.unsupported }
        var body = DER(try DER.single(0x30, envelope.take(0xa0)))
        guard envelope.bytes.isEmpty else { throw Failure.unsupported }
        _ = try body.take(2)
        _ = try body.take(0x31)
        content = try body.take(0x30)
        let certs = body.bytes.first == 0xa0 ? try body.take(0xa0) : Data()
        if body.bytes.first == 0xa1 { _ = try body.take(0xa1) }
        var signer = DER(try DER.single(0x30, body.take(0x31)))
        guard body.bytes.isEmpty else { throw Failure.unsupported }
        _ = try signer.take(2)
        if signer.bytes.first == 0x30 {
            certificate = try Self.findSigner(certs, identifier: signer.take(0x30))
        } else {
            _ = try signer.take(0x80)
            certificate = nil
        }
        var hash = DER(try signer.take(0x30))
        digestOID = try hash.take(6)
        var encoded = Data()
        if signer.bytes.first == 0xa0 {
            let start = signer.bytes
            signed = try Self.attributes(signer.take(0xa0))
            encoded = Data(start.prefix(start.count - signer.bytes.count))
            encoded[0] = 0x31
        } else { signed = [:] }
        attributes = encoded
        var alg = DER(try signer.take(0x30))
        algorithm = try alg.take(6)
        signature = try signer.take(4)
        unsigned = signer.bytes.first == 0xa1 ? try Self.attributes(signer.take(0xa1)) : [:]
        guard signer.bytes.isEmpty else { throw Failure.unsupported }
    }

    private static func attributes(_ bytes: Data) throws -> [Data: Data] {
        var reader = DER(bytes)
        var result: [Data: Data] = [:]
        while !reader.bytes.isEmpty {
            var field = DER(try reader.take(0x30))
            let id = try field.take(6)
            guard result.count < 64, result[id] == nil else { throw Failure.unsupported }
            result[id] = try field.take(0x31)
            guard field.bytes.isEmpty else { throw Failure.unsupported }
        }
        return result
    }

    private static func findSigner(_ bytes: Data, identifier: Data) throws -> SecCertificate? {
        var sid = DER(identifier)
        let issuer = try sid.take(0x30)
        let serial = try sid.take(2)
        guard sid.bytes.isEmpty else { throw Failure.unsupported }
        var reader = DER(bytes)
        var match: SecCertificate?
        for _ in 0..<32 where !reader.bytes.isEmpty {
            let start = reader.bytes
            var cert = DER(try reader.take(0x30))
            var tbs = DER(try cert.take(0x30))
            if tbs.bytes.first == 0xa0 { _ = try tbs.take(0xa0) }
            let number = try tbs.take(2)
            _ = try tbs.take(0x30)
            let authority = try tbs.take(0x30)
            if authority == issuer && number == serial {
                let raw = Data(start.prefix(start.count - reader.bytes.count))
                guard match == nil, let found = SecCertificateCreateWithData(nil, raw as CFData)
                else { throw Failure.unsupported }
                match = found
            }
        }
        guard reader.bytes.isEmpty else { throw Failure.unsupported }
        return match
    }

    var name: String? { certificate.flatMap(SignatureInspection.name) }

    var claimedTime: Date? {
        guard let bytes = signed[Self.timeOID] else { return nil }
        var value = DER(bytes)
        return try? value.date()
    }

    var stamps: [SignatureInspection.Stamp] {
        guard let tokens = unsigned[Self.tokenOID] else { return [] }
        var list = DER(tokens)
        var items: [SignatureInspection.Stamp] = []
        while !list.bytes.isEmpty, items.count < 8 {
            let start = list.bytes
            guard (try? list.take(0x30)) != nil else { return items + [.init()] }
            let bytes = Data(start.prefix(start.count - list.bytes.count))
            items.append((try? InspectedCMS(bytes).stamp()) ?? .init())
        }
        return items.isEmpty ? [.init()] : items
    }

    private func timestampInfo() throws -> Data {
        var payload = DER(content)
        guard try payload.take(6) == Self.tstOID else { throw Failure.unsupported }
        let info = try DER.single(4, payload.take(0xa0))
        guard payload.bytes.isEmpty else { throw Failure.unsupported }
        return info
    }

    func stamp() throws -> SignatureInspection.Stamp {
        var info = DER(try DER.single(0x30, timestampInfo()))
        for tag: UInt8 in [2, 6, 0x30, 2] { _ = try info.take(tag) }
        let time = try info.take(0x18)
        guard time.last == 90, time.count >= 15, time.count <= 25 else { throw Failure.unsupported }
        if time.count > 15 {
            let fraction = time.dropFirst(14).dropLast()
            guard fraction.count >= 2, fraction.first == 46, fraction.dropFirst().allSatisfy({ (48...57).contains($0) })
            else { throw Failure.unsupported }
        }
        var reader = DER(Data([0x18, 15]) + time.prefix(14) + [90])
        return .init(time: try reader.date(), authority: name)
    }

    func integrity(_ first: Data, _ second: Data) -> SignatureInspection.Integrity {
        guard (try? DER.single(6, content)) == Self.dataOID else { return .unknown }
        return verify(type: Self.dataOID, first, second)
    }

    /// A document timestamp must cover exactly this revision, and its own signature must match
    /// the embedded authority certificate. Trust in that authority is not decided here.
    func stampIntegrity(_ first: Data, _ second: Data) -> SignatureInspection.Integrity {
        guard let info = try? timestampInfo(), let imprint = try? Self.imprint(info) else { return .unknown }
        let computed: Data
        switch imprint.algorithm {
        case Self.sha2 + [1]: computed = Self.hash(SHA256.self, first, second)
        case Self.sha2 + [2]: computed = Self.hash(SHA384.self, first, second)
        case Self.sha2 + [3]: computed = Self.hash(SHA512.self, first, second)
        default: return .unknown
        }
        guard computed == imprint.digest else { return .mismatch }
        return verify(type: Self.tstOID, info, Data())
    }

    private static func imprint(_ info: Data) throws -> (algorithm: Data, digest: Data) {
        var fields = DER(try DER.single(0x30, info))
        for tag: UInt8 in [2, 6] { _ = try fields.take(tag) }
        var value = DER(try fields.take(0x30))
        var method = DER(try value.take(0x30))
        let algorithm = Data(try method.take(6)), digest = Data(try value.take(4))
        guard value.bytes.isEmpty else { throw Failure.unsupported }
        return (algorithm, digest)
    }

    private static func hash<H: HashFunction>(_ type: H.Type, _ first: Data, _ second: Data) -> Data {
        var hasher = H()
        hasher.update(data: first)
        hasher.update(data: second)
        return Data(hasher.finalize())
    }

    private func verify(type expected: Data, _ first: Data, _ second: Data) -> SignatureInspection.Integrity {
        guard let certificate, let key = SecCertificateCopyKey(certificate),
              let claim = signed[Self.digestOID], let digest = try? DER.single(4, claim),
              let type = signed[Self.contentOID], (try? DER.single(6, type)) == expected else { return .unknown }
        func hash<H: HashFunction>(_ type: H.Type) -> Data { Self.hash(type, first, second) }
        let rsa = Self.pkcs + [1]
        let ec = Data([42, 134, 72, 206, 61, 4, 3])
        let method: SecKeyAlgorithm
        let computed: Data
        switch (digestOID, algorithm) {
        case (Self.sha2 + [1], rsa + [1]), (Self.sha2 + [1], rsa + [11]):
            computed = hash(SHA256.self); method = .rsaSignatureMessagePKCS1v15SHA256
        case (Self.sha2 + [2], rsa + [1]), (Self.sha2 + [2], rsa + [12]):
            computed = hash(SHA384.self); method = .rsaSignatureMessagePKCS1v15SHA384
        case (Self.sha2 + [3], rsa + [1]), (Self.sha2 + [3], rsa + [13]):
            computed = hash(SHA512.self); method = .rsaSignatureMessagePKCS1v15SHA512
        case (Self.sha2 + [1], ec + [2]):
            computed = hash(SHA256.self); method = .ecdsaSignatureMessageX962SHA256
        case (Self.sha2 + [2], ec + [3]):
            computed = hash(SHA384.self); method = .ecdsaSignatureMessageX962SHA384
        case (Self.sha2 + [3], ec + [4]):
            computed = hash(SHA512.self); method = .ecdsaSignatureMessageX962SHA512
        default: return .unknown
        }
        guard SecKeyIsAlgorithmSupported(key, .verify, method) else { return .unknown }
        guard computed == digest,
              SecKeyVerifySignature(key, method, attributes as CFData, signature as CFData, nil)
        else { return .mismatch }
        return .intact
    }
}
