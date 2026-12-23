import CryptoKit
import Foundation
import Security

// Probe-specific offline checks. The supplied public ACA2 is the only anchor.
// This does not establish revocation status, trusted-list history or legal qualification.
enum PeerQualifiedCertificate {
    enum Failure: Error { case issuer, leaf, time, usage, statements, path }

    // https://eidrep1.disig.sk/svkeidaca2/cert/svkeidaca2.der
    private static let pin = Data([
        0xac, 0x0a, 0xb4, 0xa6, 0x6a, 0xad, 0xb0, 0xf2, 0xd8, 0xc6, 0xd7, 0x2a, 0xee, 0x36, 0x47, 0x63,
        0xc6, 0x6b, 0x78, 0xbd, 0x92, 0x7f, 0xbc, 0x9d, 0x44, 0x87, 0x80, 0xfb, 0x04, 0xfb, 0xfe, 0x15,
    ])

    static func check(leaf: Data, issuer: Data) throws -> SecKey {
        try check(leaf: leaf, issuer: issuer, anchorHash: pin)
    }

    #if os(macOS) && QUALIFIED_SELECTION_TESTS
    static func synthetic(leaf: Data, issuer: Data, anchorHash: Data) throws -> SecKey {
        try check(leaf: leaf, issuer: issuer, anchorHash: anchorHash)
    }
    #endif

    private static func check(leaf: Data, issuer: Data, anchorHash: Data) throws -> SecKey {
        guard SHA256.hash(data: issuer).elementsEqual(anchorHash), leaf != issuer,
              let anchor = SecCertificateCreateWithData(nil, issuer as CFData) else { throw Failure.issuer }
        guard (1...65_535).contains(leaf.count),
              let certificate = SecCertificateCreateWithData(nil, leaf as CFData),
              let key = SecCertificateCopyKey(certificate),
              (256...512).contains(SecKeyGetBlockSize(key)),
              SecKeyIsAlgorithmSupported(key, .verify, .rsaSignatureMessagePKCS1v15SHA256)
        else { throw Failure.leaf }
        let pss = try checkExtensions(leaf)
        if let pss {
            guard let issuerName = SecCertificateCopyNormalizedIssuerSequence(certificate),
                  let subjectName = SecCertificateCopyNormalizedSubjectSequence(anchor),
                  CFEqual(issuerName, subjectName), let issuerKey = SecCertificateCopyKey(anchor),
                  SecKeyIsAlgorithmSupported(issuerKey, .verify, pss.algorithm),
                  SecKeyVerifySignature(issuerKey, pss.algorithm, pss.tbs as CFData, pss.signature as CFData, nil)
            else { throw Failure.path }
            return key
        }
        var candidate: SecTrust?
        guard SecTrustCreateWithCertificates([certificate, anchor] as CFArray,
                                             SecPolicyCreateBasicX509(), &candidate) == errSecSuccess,
              let trust = candidate,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              chain.count == 2, CFEqual(chain[0], certificate), CFEqual(chain[1], anchor)
        else { throw Failure.path }
        return key
    }

    // macOS SecTrust rejects a valid, synthetic OpenSSL PSS chain. Select this
    // strict single-issuer path by AlgorithmIdentifier, never after a trust failure.
    private struct PSS {
        let algorithm: SecKeyAlgorithm
        let tbs, signature: Data
    }

    // RFC 4055 sections 2 and 3. Accept the exact MGF1 and salt lengths implemented
    // by SecKey's SHA-2 PSS algorithms. Trailer field 1 is DEFAULT and omitted.
    private static func pssAlgorithm(_ parameters: Data) throws -> SecKeyAlgorithm {
        var params = DER(try DER.single(0x30, parameters))
        func hashID(_ encoded: Data) throws -> UInt8 {
            var hash = DER(try DER.single(0x30, encoded))
            let oid = try hash.take(0x06)
            guard oid.dropLast() == Data([0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2]), let suffix = oid.last,
                  hash.bytes.isEmpty || hash.bytes == Data([5, 0]) else { throw Failure.path }
            return suffix
        }
        let digest = try hashID(params.take(0xa0))
        var mask = DER(try DER.single(0x30, params.take(0xa1)))
        guard try mask.take(6) == Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 8]),
              try hashID(mask.bytes) == digest else { throw Failure.path }
        let salt = try DER.single(2, params.take(0xa2))
        guard params.bytes.isEmpty else { throw Failure.path }
        switch (digest, salt) {
        case (1, Data([32])): return .rsaSignatureMessagePSSSHA256
        case (2, Data([48])): return .rsaSignatureMessagePSSSHA384
        case (3, Data([64])): return .rsaSignatureMessagePSSSHA512
        default: throw Failure.path
        }
    }

    private static func checkExtensions(_ leaf: Data) throws -> PSS? {
        let body = try DER.single(0x30, leaf)
        var certificate = DER(body)
        var tbs = DER(try certificate.take(0x30))
        let encodedTBS = body.prefix(body.count - certificate.bytes.count)
        let algorithm = try certificate.take(0x30)
        let bits = try certificate.take(0x03)
        guard certificate.bytes.isEmpty, bits.first == 0 else { throw Failure.leaf }
        var outer = DER(algorithm)
        let isPSS = try outer.take(6) == Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 10])
        guard try tbs.take(0xa0) == Data([0x02, 0x01, 0x02]) else { throw Failure.leaf }
        _ = try tbs.take(0x02)
        guard try tbs.take(0x30) == algorithm else { throw Failure.leaf }
        _ = try tbs.take(0x30)
        var validity = DER(try tbs.take(0x30))
        let now = Date()
        guard try validity.date() <= now, try validity.date() >= now, validity.bytes.isEmpty
        else { throw Failure.time }
        _ = try tbs.take(0x30)
        _ = try tbs.take(0x30)
        var extensions = DER(try DER.single(0x30, tbs.take(0xa3)))
        guard tbs.bytes.isEmpty else { throw Failure.leaf }
        var seen = Set<Data>()
        var canSign = false
        var qualified = false
        while !extensions.bytes.isEmpty {
            var ext = DER(try extensions.take(0x30))
            let oid = try ext.take(0x06)
            guard seen.insert(oid).inserted else { throw Failure.leaf }
            let critical = ext.bytes.first == 0x01
            if critical {
                guard try ext.take(0x01) == Data([0xff]) else { throw Failure.leaf }
            }
            let value = try ext.take(0x04)
            guard ext.bytes.isEmpty else { throw Failure.leaf }
            switch oid {
            case Data([0x55, 0x1d, 0x0f]):
                let usage = try DER.single(0x03, value)
                guard usage.count == 2, let flags = usage.last, let padding = usage.first,
                      flags.trailingZeroBitCount == padding, flags & 0x40 != 0,
                      flags & 0x06 == 0 else { throw Failure.usage }
                canSign = true
            case Data([0x55, 0x1d, 0x13]):
                guard try DER.single(0x30, value).isEmpty else { throw Failure.usage }
            case Data([0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x01, 0x03]):
                try checkStatements(value)
                qualified = true
            default:
                if isPSS && critical { throw Failure.usage }
            }
        }
        guard canSign else { throw Failure.usage }
        guard qualified else { throw Failure.statements }
        guard isPSS else { return nil }
        return PSS(algorithm: try pssAlgorithm(outer.bytes), tbs: encodedTBS, signature: bits.dropFirst())
    }

    // Disig eID CP section 7.1, table 5. ETSI EN 319 412-5, Annex A.
    private static func checkStatements(_ value: Data) throws {
        let etsi = Data([0x04, 0x00, 0x8e, 0x46, 0x01]) // 0.4.0.1862.1
        var statements = DER(try DER.single(0x30, value))
        var ids = Set<Data>()
        while !statements.bytes.isEmpty {
            var statement = DER(try statements.take(0x30))
            let id = try statement.take(0x06)
            guard ids.insert(id).inserted else { throw Failure.statements }
            if id == etsi + [1] || id == etsi + [4] {
                guard statement.bytes.isEmpty else { throw Failure.statements }
            } else if id == etsi + [6] {
                let purpose = try DER.single(0x30, statement.bytes)
                guard try DER.single(0x06, purpose) == etsi + [6, 1] else { throw Failure.statements }
            }
        }
        guard ids.contains(etsi + [1]), ids.contains(etsi + [4]) else { throw Failure.statements }
    }
}
