import CryptoKit
import Foundation
import Security

/// Deliberately narrow BOSA RFC 3161 profile for the generated sample.
/// The leaf pins are the TSU service identities in BE list 85. Matching a
/// snapshot does not constitute a live trust-list or revocation decision.
enum PeerTimestamp {
    enum Failure: Error { case input, status, profile, imprint, nonce, clock, snapshot, certificate, attributes, signature }

    static let maxReplyBytes = 16 * 1024
    static let maxTokenBytes = 12 * 1024

    // Intersection of the verified BE 85 / EU LOTL 399 snapshot, Belgium Root
    // CA6 CRL #12 and Timestamp CA CRL #427. The latter is limiting. Refresh
    // the evidence and pins together (2026-12-16 09:19:47Z to 12-23 09:19:46Z).
    static func snapshotValid(at date: Date = Date()) -> Bool {
        #if LOCAL_SIGNING
        LocalTimestampTrust.valid(at: date)
        #else
        (1_797_412_787.0..<1_798_017_586.0).contains(date.timeIntervalSince1970)
        #endif
    }

    // SHA-256 of exact DER, in the certificate SET order used by BOSA.
    private static let rootPin = "nIcryXmnwJpY1KJ0wZnlyxbPqblhjZi8mpmI6YS4SVw=" // Belgium Root CA6
    private static let caPin = "XnCxa1IVh0MsFKcrH8y3g0xImgyIPENgVVqb2/NDLUA=" // Timestamp CA 202101
    private static let unitPins: Set<String> = [
        "YXJsGHiJpgbdqGghofrzxf9fShFiVKIyWJNlXH5F9k8=", // TSU 202301
        "5poy6nB8ccFjP3ycv8YPkCxQCB2XRzFj6/cJjV3zbzA="  // TSU 202302
    ]

    private static let sha256 = Data([6, 9, 0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 1])
    private static let ecdsa256 = Data([6, 8, 0x2a, 0x86, 0x48, 0xce, 0x3d, 4, 3, 2])
    private static let ecdsa384 = Data([6, 8, 0x2a, 0x86, 0x48, 0xce, 0x3d, 4, 3, 3])
    private static let pkcs = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1])
    private static let tstInfo = pkcs + [9, 16, 1, 4]
    private static let policy = Data([0x60, 0x38, 0x0d, 6, 3, 1, 0x87, 0x68]) // 2.16.56.13.6.3.1.1000
    private static let v1 = Data([2, 1, 1])

    // All callers use bounded inputs smaller than maxReplyBytes.
    private static func item(_ tag: UInt8, _ body: Data) -> Data {
        let n = body.count
        let length: [UInt8] = n < 128 ? [UInt8(n)] :
            n < 256 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 255)]
        return Data([tag] + length) + body
    }

    private static func sequence(_ body: Data) -> Data { item(0x30, body) }
    private static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    private static func validNonce(_ nonce: Data) -> Bool {
        nonce.count == 16 && (1...127).contains(nonce.first ?? 0)
    }

    private static func messageImprint(_ digest: Data) -> Data {
        sequence(sha256 + [5, 0]) + item(4, digest)
    }

    /// The caller has already hashed the PDF byte ranges or raw signature value exactly once.
    static func request(imprint: Data, nonce: Data, now: Date = Date()) throws -> Data {
        guard snapshotValid(at: now) else { throw Failure.snapshot }
        guard imprint.count == 32, validNonce(nonce) else { throw Failure.input }
        return sequence(v1 + sequence(messageImprint(imprint)) + item(2, nonce) + Data([1, 1, 0xff]))
    }

    static func response(_ reply: Data, imprint: Data, nonce: Data, now: Date = Date()) throws -> Data {
        guard snapshotValid(at: now) else { throw Failure.snapshot }
        guard reply.count <= maxReplyBytes, validNonce(nonce) else { throw Failure.input }
        var result = DER(try DER.single(0x30, reply))
        var status = DER(try result.take(0x30))
        guard try status.take(2) == Data([0]) else { throw Failure.status }
        if !status.bytes.isEmpty {
            let text = try DER.single(0x0c, DER.single(0x30, status.bytes))
            guard text == Data("Operation Okay".utf8) else { throw Failure.status }
        }
        let token = Data(result.bytes)
        _ = try check(token, digest: imprint, nonce: nonce, now: now)
        return token
    }

    /// On the peer the exact file/imprint is known but the other peer's request nonce is not.
    /// A DocTimeStamp can predate the invitation and its on-screen review.
    @discardableResult
    static func verify(_ token: Data, imprint: Data, now: Date = Date()) throws -> Date {
        try check(token, digest: imprint, nonce: nil, now: now)
    }

    private static func check(_ token: Data, digest: Data, nonce: Data?, now: Date) throws -> Date {
        guard snapshotValid(at: now) else { throw Failure.snapshot }
        guard token.count <= maxTokenBytes, digest.count == 32 else { throw Failure.input }
        var content = DER(try DER.single(0x30, token))
        guard try content.take(6) == pkcs + [7, 2] else { throw Failure.profile }
        var body = DER(try DER.single(0x30, DER.single(0xa0, content.bytes)))
        guard try body.take(2) == Data([3]), try body.take(0x31) == sequence(sha256)
        else { throw Failure.profile }
        var encapsulated = DER(try body.take(0x30))
        guard try encapsulated.take(6) == tstInfo else { throw Failure.profile }
        let info = try DER.single(4, DER.single(0xa0, encapsulated.bytes))
        let certs = try body.take(0xa0)
        let signer = try DER.single(0x30, DER.single(0x31, body.bytes))
        let instant = try timestamp(info, digest: digest, nonce: nonce, now: now)
        let unit = try checkedUnit(certs, instant: instant.time)
        guard instant.name == unit.subject else { throw Failure.certificate }
        try checkSigner(signer, info: info, unit: unit, time: instant.time)
        return instant.time
    }

    private static func timestamp(_ info: Data, digest: Data, nonce: Data?, now: Date) throws
        -> (time: Date, name: Data) {
        var fields = DER(try DER.single(0x30, info))
        guard try fields.take(2) == Data([1]), try fields.take(6) == policy else { throw Failure.profile }
        guard try fields.take(0x30) == messageImprint(digest) else { throw Failure.imprint }
        let serial = try fields.take(2)
        guard positive(serial, max: 21), fields.bytes.first == 0x18 else { throw Failure.profile }
        let time = try fields.date()
        guard snapshotValid(at: time) else { throw Failure.snapshot }
        let age = now.timeIntervalSince(time)
        guard (-10.0...(nonce == nil ? 1800.0 : 90.0)).contains(age) else { throw Failure.clock }
        guard try fields.take(0x30) == v1 else { throw Failure.profile } // accuracy: one second
        let echoed = try fields.take(2)
        guard validNonce(echoed), nonce == nil || nonce == echoed else { throw Failure.nonce }
        let name = try DER.single(0xa4, fields.take(0xa0))
        // Exactly the observed non-critical qcStatements for a qualified time stamp.
        let qc = Data([0x30, 0x19, 6, 8, 0x2b, 6, 1, 5, 5, 7, 1, 3, 4, 0x0d, 0x30, 0x0b, 0x30,
                       9, 6, 7, 4, 0, 0x81, 0x97, 0x5e, 1, 1])
        guard try DER.single(0xa1, fields.bytes) == qc else { throw Failure.profile }
        return (time, name)
    }

    private static func positive(_ value: Data, max: Int) -> Bool {
        guard let first = value.first, value.count <= max, first < 128 else { return false }
        return first != 0 || (value.dropFirst().first ?? 0) >= 128
    }

    private struct Certificate {
        let digest: Data
        let key: SecKey
        let serial, issuer, subject, tbs, signature: Data
    }

    private static func certificate(_ bytes: Data, pins: Set<String>, instant: Date, isUnit: Bool) throws
        -> Certificate {
        let encoded = sequence(bytes)
        let digest = hash(encoded)
        guard pins.contains(digest.base64EncodedString()),
              let cert = SecCertificateCreateWithData(nil, encoded as CFData),
              let key = SecCertificateCopyKey(cert) else { throw Failure.certificate }
        var container = DER(bytes)
        let tbs = try container.take(0x30)
        guard try container.take(0x30) == ecdsa384 else { throw Failure.certificate }
        let signature = try DER.single(3, container.bytes)
        guard signature.first == 0 else { throw Failure.certificate }
        var fields = DER(tbs)
        guard try fields.take(0xa0) == Data([2, 1, 2]) else { throw Failure.certificate }
        let serial = item(2, try fields.take(2))
        guard try fields.take(0x30) == ecdsa384 else { throw Failure.certificate }
        let issuer = sequence(try fields.take(0x30))
        var validity = DER(try fields.take(0x30))
        guard try validity.date() <= instant, try validity.date() >= instant, validity.bytes.isEmpty
        else { throw Failure.certificate }
        let subject = sequence(try fields.take(0x30))
        if isUnit {
            _ = try fields.take(0x30)
            try checkUsage(DER.single(0x30, DER.single(0xa3, fields.bytes)))
        }
        return Certificate(digest: digest, key: key, serial: serial, issuer: issuer, subject: subject,
                           tbs: sequence(tbs), signature: Data(signature.dropFirst()))
    }

    private static func checkUsage(_ encoded: Data) throws {
        var fields = DER(encoded)
        var seen = Set<Data>()
        while !fields.bytes.isEmpty {
            var ext = DER(try fields.take(0x30))
            let oid = try ext.take(6)
            let critical = ext.bytes.first == 1
            if critical {
                guard try ext.take(1) == Data([0xff]) else { throw Failure.certificate }
            }
            let value = try DER.single(4, ext.bytes)
            guard seen.insert(oid).inserted else { throw Failure.certificate }
            switch oid {
            case Data([0x55, 0x1d, 0x25]): // critical and only id-kp-timeStamping
                guard critical, value == Data([0x30, 10, 6, 8, 0x2b, 6, 1, 5, 5, 7, 3, 8])
                else { throw Failure.certificate }
            case Data([0x55, 0x1d, 0x0f]): // digitalSignature only
                guard critical, value == Data([3, 2, 7, 0x80]) else { throw Failure.certificate }
            case Data([0x55, 0x1d, 0x13]):
                guard value == Data([0x30, 0]) else { throw Failure.certificate }
            default:
                if critical { throw Failure.certificate }
            }
        }
        guard seen.contains(Data([0x55, 0x1d, 0x25])), seen.contains(Data([0x55, 0x1d, 0x0f]))
        else { throw Failure.certificate }
    }

    private static func checkedUnit(_ bytes: Data, instant: Date) throws -> Certificate {
        var chain = DER(bytes)
        let root = try certificate(chain.take(0x30), pins: [rootPin], instant: instant, isUnit: false)
        let ca = try certificate(chain.take(0x30), pins: [caPin], instant: instant, isUnit: false)
        let unit = try certificate(DER.single(0x30, chain.bytes), pins: unitPins, instant: instant, isUnit: true)
        for (child, parent) in [(unit, ca), (ca, root), (root, root)] {
            guard child.issuer == parent.subject,
                  SecKeyVerifySignature(parent.key, .ecdsaSignatureMessageX962SHA384,
                                        child.tbs as CFData, child.signature as CFData, nil)
            else { throw Failure.certificate }
        }
        return unit
    }

    private static func attribute(_ suffix: [UInt8], _ value: Data) -> Data {
        sequence(item(6, pkcs + [9] + Data(suffix)) + item(0x31, value))
    }

    private static func checkSigner(_ encoded: Data, info: Data, unit: Certificate, time: Date) throws {
        var signer = DER(encoded)
        guard try signer.take(2) == Data([1]), try signer.take(0x30) == unit.issuer + unit.serial,
              try signer.take(0x30) == sha256 else { throw Failure.certificate }
        let attrs = try signer.take(0xa0)
        guard try signer.take(0x30) == ecdsa256 else { throw Failure.signature }
        let sig = try DER.single(4, signer.bytes)
        var components = DER(try DER.single(0x30, sig))
        guard positive(try components.take(2), max: 33), positive(try components.take(2), max: 33),
              components.bytes.isEmpty else { throw Failure.signature }

        // Recreate the entire canonical SET including the ESSCertIDv2 hash,
        // issuer and serial. No duplicate attributes, alternative signer or suffix.
        var entries = DER(attrs)
        _ = try entries.take(0x30)
        var claimed = DER(try entries.take(0x30))
        _ = try claimed.take(6)
        var signingTime = DER(try DER.single(0x31, claimed.bytes))
        let timeBytes = signingTime.bytes
        guard timeBytes.first == 0x17, abs(try signingTime.date().timeIntervalSince(time)) <= 2,
              signingTime.bytes.isEmpty else { throw Failure.attributes }
        let names = sequence(item(0xa4, unit.issuer))
        let ess = sequence(item(4, unit.digest) + sequence(names + unit.serial))
        let algorithms = sequence(sequence(sha256) + item(0xa1, ecdsa256))
        let expected = [
            attribute([3], item(6, tstInfo)),
            attribute([5], timeBytes),
            attribute([52], algorithms),
            attribute([4], item(4, hash(info))),
            attribute([16, 2, 47], sequence(sequence(ess)))
        ].reduce(Data(), +)
        guard attrs == expected else { throw Failure.attributes }
        guard SecKeyVerifySignature(unit.key, .ecdsaSignatureMessageX962SHA256,
                                    item(0x31, expected) as CFData, sig as CFData, nil)
        else { throw Failure.signature }
    }
}
