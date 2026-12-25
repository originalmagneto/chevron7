import CryptoKit
import Foundation
import Security

/// One detached CMS signer. The device experiment accepts only its fixed sample.
/// RFC 5652 sections 5.3 to 5.5 and RFC 5035 section 3. PDF /M supplies the claimed time.
struct PeerCMS {
    enum Failure: Error { case profile, issuer, signature, encoding }
    // A conservative review aid for the first-contact sample. Equal names
    // cannot distinguish namesakes or establish a representative's authority.
    static func normalizedName(_ value: String) -> String? {
        guard value.utf8.count <= 640, !value.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
        }) else { return nil }
        let name = value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .precomposedStringWithCanonicalMapping.lowercased(with: Locale(identifier: "sk_SK"))
        return !name.isEmpty && name.count <= 160 ? name : nil
    }

    static func commonName(_ leaf: Data) -> String? {
        guard let certificate = SecCertificateCreateWithData(nil, leaf as CFData) else { return nil }
        var name: CFString?
        guard SecCertificateCopyCommonName(certificate, &name) == errSecSuccess,
              let value = name as String? else { return nil }
        return normalizedName(value)
    }

    #if LOCAL_SIGNING
    private let certificates: Data
    #else
    private let leaf: Data
    private var certificates: Data { leaf }
    #endif
    private let issuerSerial: Data
    private let attributes: Data
    private let key: SecKey
    var signingInput: Data { Self.item(0x31, attributes) }

    private static let v1 = Data([2, 1, 1])
    private static let sha256 = Data([0x30, 0x0b, 6, 9, 0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 1])
    private static let rsa = Data([0x30, 0x0d, 6, 9, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 1, 5, 0])
    private static let pkcs = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1])
    private static let content = item(6, pkcs + Data([7, 1]))
    private static let signed = item(6, pkcs + Data([7, 2]))

    private static func item(_ tag: UInt8, _ body: Data) -> Data {
        // The leaf, RSA value and optional time-stamp token are bounded before encoding.
        let n = body.count
        let length: [UInt8] = n < 128 ? [UInt8(n)] :
            n < 256 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 255)]
        return Data([tag] + length) + body
    }

    private static func sequence(_ body: Data) -> Data { item(0x30, body) }
    private static func attribute(_ suffix: [UInt8], _ value: Data) -> Data {
        sequence(item(6, pkcs + Data([9]) + Data(suffix)) + item(0x31, value))
    }

    #if LOCAL_SIGNING
    init(pdf: LocalPDF, leaf: Data) throws {
        try self.init(digest: pdf.digest, leaf: leaf)
    }
    #else
    init(prepared: Data, leaf: Data) throws {
        try self.init(digest: PeerPDF.digest(prepared), leaf: leaf)
    }
    #endif

    private init(digest: Data, leaf: Data) throws {
        guard leaf.count <= 10240,
              let url = Bundle.main.url(forResource: "aca2", withExtension: "der") else { throw Failure.issuer }
        try self.init(digest: digest, leaf: leaf, issuer: Data(contentsOf: url))
    }

    // The Mac can recover the issuer from the embedded certificate set. The same
    // pinned ACA2 check applies regardless of where the certificate came from.
    init(digest: Data, leaf: Data, issuer: Data) throws {
        guard leaf.count <= 10240, issuer.count <= 8192 else { throw Failure.issuer }
        key = try PeerQualifiedCertificate.check(leaf: leaf, issuer: issuer)
        #if LOCAL_SIGNING
        // The implicit CertificateSet is a DER SET OF. Include the pinned
        // intermediate so a reader can construct a path without fetching it.
        certificates = [leaf, issuer].sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +)
        #else
        self.leaf = leaf
        #endif
        guard digest.count == 32 else { throw Failure.profile }

        var certificate = DER(try DER.single(0x30, leaf))
        var tbs = DER(try certificate.take(0x30))
        _ = try tbs.take(0xa0)
        let serial = try tbs.take(0x02)
        guard !serial.isEmpty, serial.count <= 32 else { throw Failure.profile }
        _ = try tbs.take(0x30)
        let issuerName = Self.sequence(try tbs.take(0x30))
        let number = Self.item(2, serial)
        issuerSerial = Self.sequence(issuerName + number)

        // SHA-256 is DEFAULT in ESSCertIDv2. DER requires omitting the DEFAULT.
        let names = Self.sequence(Self.item(0xa4, issuerName))
        let certHash = Self.item(4, Data(SHA256.hash(data: leaf)))
        let ess = Self.sequence(certHash + Self.sequence(names + number))
        let signingCertificateV2 = Self.sequence(Self.sequence(ess))
        let entries = [
            Self.attribute([3], Self.content),
            Self.attribute([4], Self.item(4, digest)),
            Self.attribute([16, 2, 47], signingCertificateV2)
        ]
        attributes = entries.sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +)
    }

    private func cms(_ signature: Data, unsignedAttributes: Data = Data()) throws -> Data {
        guard signature.count == SecKeyGetBlockSize(key), (256...512).contains(signature.count),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signingInput as CFData,
                                    signature as CFData, nil) else { throw Failure.signature }
        let identity = Self.v1 + issuerSerial + Self.sha256
        let signer = identity + Self.item(0xa0, attributes) + Self.rsa + Self.item(4, signature)
        let info = Self.sequence(signer + unsignedAttributes)
        let header = Self.v1 + Self.item(0x31, Self.sha256) + Self.sequence(Self.content)
        let body = Self.sequence(header + Self.item(0xa0, certificates) + Self.item(0x31, info))
        return Self.sequence(Self.signed + Self.item(0xa0, body))
    }

    #if LOCAL_SIGNING
    func localEnvelope(signature: Data, token: Data?) throws -> Data {
        guard let token else { return try cms(signature) }
        _ = try TimestampService.verify(token, imprint: Data(SHA256.hash(data: signature)))
        return try cms(signature, unsignedAttributes: Self.timestampAttributes(token))
    }
    #else
    func finish(signature: Data, prepared: Data) throws -> Data {
        let bytes = try cms(signature)
        let signed = try PeerPDF.embed(bytes, in: prepared)
        try Self.verify(signed: signed, original: prepared)
        return signed
    }

    // Parsing alone authenticates nothing. Both profiles below reconstruct and compare
    // the entire CMS against the expected sample, including the unsigned attributes.
    private static func components(_ pdf: Data, original: Data) throws
        -> (encoded: Data, plan: PeerCMS, signature: Data, tail: Data) {
        let encoded = try PeerPDF.extract(from: pdf, original: original)
        guard encoded.count <= 16384 else { throw Failure.encoding }
        var envelope = DER(try DER.single(0x30, encoded))
        _ = try envelope.take(6)
        var body = DER(try DER.single(0x30, envelope.take(0xa0)))
        _ = try body.take(2)
        _ = try body.take(0x31)
        _ = try body.take(0x30)
        let cert = Data(try body.take(0xa0))
        var signer = DER(try DER.single(0x30, body.take(0x31)))
        for tag: UInt8 in [2, 0x30, 0x30, 0xa0, 0x30] { _ = try signer.take(tag) }
        let signature = Data(try signer.take(4))
        return (encoded, try PeerCMS(prepared: original, leaf: cert), signature, signer.bytes)
    }

    @discardableResult
    static func verify(signed pdf: Data, original: Data) throws -> Data {
        let parts = try components(pdf, original: original)
        guard parts.tail.isEmpty, try parts.plan.cms(parts.signature) == parts.encoded else {
            throw Failure.encoding
        }
        return Data(SHA256.hash(data: parts.plan.leaf))
    }
    #endif

    #if PROBE_TIMESTAMP || LOCAL_SIGNING
    // RFC 3161 Appendix A. SignerInfo.unsignedAttrs is [1] IMPLICIT SET OF
    // Attribute. Its sole value is the unmodified ContentInfo, never a TimeStampResp.
    private static func timestampAttributes(_ token: Data) throws -> Data {
        guard token.count <= 16384, try !DER.single(0x30, token).isEmpty else { throw Failure.encoding }
        return item(0xa1, attribute([16, 2, 14], token))
    }
    #endif

    #if PROBE_TIMESTAMP && !LOCAL_SIGNING
    func finishStamped(signature: Data, prepared: Data, token: Data) throws -> Data {
        let cms = try cms(signature, unsignedAttributes: Self.timestampAttributes(token))
        let result = try PeerPDF.embed(cms, in: prepared)
        try Self.verifyStamped(signed: result, original: prepared)
        return result
    }

    @discardableResult
    static func verifyStamped(signed pdf: Data, original: Data, expectedHolder: String? = nil) throws -> Data {
        let parts = try components(pdf, original: original)
        var attribute = DER(try DER.single(0x30, DER.single(0xa1, parts.tail)))
        _ = try attribute.take(6)
        let token = Data(try attribute.take(0x31))
        let expected = try timestampAttributes(token)
        guard try parts.plan.cms(parts.signature, unsignedAttributes: expected) == parts.encoded else {
            throw Failure.encoding
        }
        // Hash only the OCTET STRING value of the card signature, without its DER header.
        if let expectedHolder, commonName(parts.plan.leaf) != expectedHolder { throw Failure.profile }
        let stampTime = try PeerTimestamp.verify(token, imprint: Data(SHA256.hash(data: parts.signature)))
        if let documentTime = try PeerPDF.documentStampDate(original), documentTime > stampTime {
            throw Failure.encoding
        }
        return Data(SHA256.hash(data: parts.plan.leaf))
    }
    #endif
}
