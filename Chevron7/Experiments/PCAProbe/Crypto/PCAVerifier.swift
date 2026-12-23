import CryptoKit
import Foundation
import Security

/// Offline proof of possession only. No revocation, identity matching or BOK attestation.
enum PCAVerifier {
    // SHA-256 of https://eidrep1.disig.sk/svkeidpca/cert/svkeidpca.der
    private static let pca = PinnedPCA(digest: [
        0x31, 0x30, 0x9f, 0xde, 0xd8, 0xfa, 0xdf, 0x1e, 0x48, 0x40, 0x14, 0xac, 0x41, 0xc4, 0xaf, 0x96,
        0xe2, 0x28, 0xcc, 0x24, 0x2b, 0x2e, 0xde, 0x2e, 0x38, 0x6e, 0xfb, 0x29, 0xcd, 0xe3, 0x4e, 0x28,
    ])

    static func check(leaf: Data, issuer: Data) throws {
        _ = try pca.checkedKey(leaf: leaf, issuer: issuer)
    }

    static func verify(signature: Data, message: Data, leaf: Data, issuer: Data) throws {
        try pca.verify(signature: signature, message: message, leaf: leaf, issuer: issuer)
    }
}

enum PCAFailure: Error {
    case wrongIssuer, malformedCertificate, outsideValidity, wrongPurpose, invalidCertificateSignature
    case invalidChallengeSignature
}

/// One direct issuer, no chain discovery. The offline test harness supplies its own synthetic pin.
struct PinnedPCA {
    let digest: [UInt8]

    func checkedKey(leaf: Data, issuer: Data, at now: Date = Date()) throws -> SecKey {
        guard SHA256.hash(data: issuer).elementsEqual(digest), leaf != issuer else {
            throw PCAFailure.wrongIssuer
        }
        let ca = try PCACertificate(issuer, at: now)
        let client = try PCACertificate(leaf, at: now)
        guard let subject = SecCertificateCopyNormalizedSubjectSequence(ca.certificate),
              let name = SecCertificateCopyNormalizedIssuerSequence(client.certificate),
              CFEqual(subject, name) else { throw PCAFailure.wrongIssuer }

        guard Self.valid(client.signature, for: client.signedBytes, with: ca.key) else {
            throw PCAFailure.invalidCertificateSignature
        }
        try client.requireClientAuthentication()
        return client.key
    }

    func verify(signature: Data, message: Data, leaf: Data, issuer: Data) throws {
        let key = try checkedKey(leaf: leaf, issuer: issuer)
        guard !message.isEmpty, Self.valid(signature, for: message, with: key) else {
            throw PCAFailure.invalidChallengeSignature
        }
    }

    private static func valid(_ signature: Data, for message: Data, with key: SecKey) -> Bool {
        signature.count == SecKeyGetBlockSize(key) &&
            SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                  message as CFData, signature as CFData, nil)
    }
}

// iOS 17 lacks the public certificate date and extension accessors. Parse only the
// RSA/SHA-256 v3 profile used by SVK eID PCA, retaining the exact signed DER bytes.
private struct PCACertificate {
    let certificate: SecCertificate
    let key: SecKey
    let signedBytes: Data
    let signature: Data
    private let extensions: Data

    init(_ bytes: Data, at now: Date) throws {
        guard bytes.count <= 65_535,
              let certificate = SecCertificateCreateWithData(nil, bytes as CFData),
              let key = SecCertificateCopyKey(certificate),
              SecKeyGetBlockSize(key) >= 256,
              SecKeyIsAlgorithmSupported(key, .verify, .rsaSignatureMessagePKCS1v15SHA256)
        else { throw PCAFailure.malformedCertificate }
        self.certificate = certificate
        self.key = key

        var outer = DER(try DER.single(0x30, bytes))
        let encoded = outer.bytes
        var tbs = DER(try outer.take(0x30))
        signedBytes = encoded.prefix(encoded.count - outer.bytes.count)
        let algorithm = try outer.take(0x30)
        let bits = try outer.take(0x03)
        guard outer.bytes.isEmpty, bits.first == 0,
              try tbs.take(0xa0) == Data([0x02, 0x01, 0x02]),
              !(try tbs.take(0x02)).isEmpty,
              try tbs.take(0x30) == algorithm,
              algorithm == Data([0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b, 0x05, 0x00])
        else { throw PCAFailure.malformedCertificate }
        signature = bits.dropFirst()
        _ = try tbs.take(0x30) // issuer
        var validity = DER(try tbs.take(0x30))
        let start = try validity.date()
        let end = try validity.date()
        guard validity.bytes.isEmpty, start <= now, now <= end else { throw PCAFailure.outsideValidity }
        _ = try tbs.take(0x30) // subject
        _ = try tbs.take(0x30) // subjectPublicKeyInfo
        extensions = try DER.single(0x30, tbs.take(0xa3))
        guard tbs.bytes.isEmpty else { throw PCAFailure.malformedCertificate }
    }

    func requireClientAuthentication() throws {
        var list = DER(extensions)
        var seen = Set<Data>()
        var canSign = false
        var clientAuth = false
        while !list.bytes.isEmpty {
            var ext = DER(try list.take(0x30))
            let oid = try ext.take(0x06)
            guard seen.insert(oid).inserted else { throw PCAFailure.malformedCertificate }
            let critical = ext.bytes.first == 0x01
            if critical, try ext.take(0x01) != Data([0xff]) { throw PCAFailure.malformedCertificate }
            let value = try ext.take(0x04)
            guard ext.bytes.isEmpty else { throw PCAFailure.malformedCertificate }
            switch oid {
            case Data([0x55, 0x1d, 0x0f]): // KeyUsage
                let bits = try DER.single(0x03, value)
                guard bits.count == 2, let unused = bits.first, unused < 8,
                      let flags = bits.last, flags.trailingZeroBitCount == unused else {
                    throw PCAFailure.malformedCertificate
                }
                canSign = flags & 0x80 != 0 && flags & 0x06 == 0 // digitalSignature, no CA/CRL signing
            case Data([0x55, 0x1d, 0x25]): // ExtendedKeyUsage
                var purposes = DER(try DER.single(0x30, value))
                while !purposes.bytes.isEmpty {
                    if try purposes.take(0x06) == Data([0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x02]) {
                        clientAuth = true
                    }
                }
            case Data([0x55, 0x1d, 0x13]): // BasicConstraints, absent or CA=false
                guard try DER.single(0x30, value).isEmpty else { throw PCAFailure.wrongPurpose }
            case Data([0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x01, 0x03]): // QCStatements
                throw PCAFailure.wrongPurpose
            default:
                if critical { throw PCAFailure.wrongPurpose }
            }
        }
        guard canSign, clientAuth else { throw PCAFailure.wrongPurpose }
    }
}

/// A bounded, nonrecursive reader for the tags used above. Reject indefinite and nonminimal lengths.
struct DER {
    private(set) var bytes: Data

    init(_ bytes: Data) { self.bytes = bytes }

    static func single(_ tag: UInt8, _ encoded: Data) throws -> Data {
        var reader = DER(encoded)
        let value = try reader.take(tag)
        guard reader.bytes.isEmpty else { throw PCAFailure.malformedCertificate }
        return value
    }

    mutating func take(_ tag: UInt8) throws -> Data {
        guard bytes.popFirst() == tag, let length = bytes.popFirst() else {
            throw PCAFailure.malformedCertificate
        }
        var count = Int(length)
        if length >= 128 {
            guard length == 0x81 || length == 0x82, bytes.first != 0 else {
                throw PCAFailure.malformedCertificate
            }
            count = 0
            for _ in 0..<(length & 0x7f) {
                guard let byte = bytes.popFirst() else { throw PCAFailure.malformedCertificate }
                count = count * 256 + Int(byte)
            }
            guard count >= 128 else { throw PCAFailure.malformedCertificate }
        }
        guard bytes.count >= count else { throw PCAFailure.malformedCertificate }
        let value = bytes.prefix(count)
        bytes = bytes.dropFirst(count)
        return value
    }

    mutating func date() throws -> Date {
        guard let tag = bytes.first, tag == 0x17 || tag == 0x18 else {
            throw PCAFailure.malformedCertificate
        }
        let value = try take(tag)
        guard value.count == (tag == 0x17 ? 13 : 15), value.last == 0x5a,
              value.dropLast().allSatisfy({ (48...57).contains($0) }) else {
            throw PCAFailure.malformedCertificate
        }
        var text = String(decoding: value.dropLast(), as: UTF8.self)
        if tag == 0x17 { text = (text.prefix(2) < "50" ? "20" : "19") + text }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        guard let result = formatter.date(from: text), formatter.string(from: result) == text else {
            throw PCAFailure.malformedCertificate
        }
        return result
    }
}
