import Foundation

/// Only accepts the canonical revision written by this version of Chevron7.
enum NearbyVerification {
    enum Failure: Error { case input, envelope, restricted, otherPerson }

    static let maxOriginal = 32 * 1024 * 1024
    static let maxSigned = 34 * 1024 * 1024

    /// The same decision the iPhone makes before it shows the document. Every
    /// existing signature must match its own revision before another is added.
    static func preflight(_ original: Data) throws {
        guard try PDFReview.prepare(original).maySign else { throw Failure.restricted }
    }

    /// The access certificate already verified for this request. Its holder and the holder of the
    /// signing certificate must carry the same name, otherwise somebody else signed the document.
    static func verify(original: Data, signed: Data, access: Data) async throws {
        let signer = try await verify(original: original, signed: signed)
        guard let expected = PeerCMS.commonName(access), PeerCMS.commonName(signer) == expected else {
            throw Failure.otherPerson
        }
    }

    /// Returns the signing certificate of the verified revision.
    @discardableResult
    static func verify(original: Data, signed: Data) async throws -> Data {
        guard (1...maxOriginal).contains(original.count),
              signed.count > original.count, signed.count <= maxSigned else { throw Failure.input }
        try preflight(original)
        let revision = try LocalPDF.returnedRevision(signed, for: original)
        let fields = try Fields(revision.cms)

        // The certificate SET is sorted by full DER, not by trust order. In
        // either position the issuer must match the independent ACA2 pin.
        let plan: PeerCMS, leaf: Data
        if let first = try? PeerCMS(digest: revision.digest, leaf: fields.first, issuer: fields.second) {
            (plan, leaf) = (first, fields.first)
        } else {
            (plan, leaf) = (try PeerCMS(digest: revision.digest, leaf: fields.second, issuer: fields.first), fields.second)
        }
        try await LocalTimestampTrust.prepare()
        let rebuilt = try plan.localEnvelope(signature: fields.signature, token: fields.token)
        guard rebuilt == revision.cms else { throw Failure.envelope }
        return leaf
    }

    /// Extract only the untrusted inputs needed to reconstruct the *entire*
    /// envelope. Any unexpected identifier, attribute or padding then fails.
    private struct Fields {
        let first, second, signature, token: Data

        init(_ encoded: Data) throws {
            var envelope = DER(try DER.single(0x30, encoded))
            _ = try envelope.take(6)
            var body = DER(try DER.single(0x30, DER.single(0xa0, envelope.bytes)))
            for tag: UInt8 in [2, 0x31, 0x30] { _ = try body.take(tag) }
            let pair = try body.take(0xa0)
            var certs = DER(pair)
            _ = try certs.take(0x30)
            first = Data(pair.prefix(pair.count - certs.bytes.count))
            second = Data(certs.bytes)
            _ = try DER.single(0x30, second)

            var signer = DER(try DER.single(0x30, DER.single(0x31, body.bytes)))
            for tag: UInt8 in [2, 0x30, 0x30, 0xa0, 0x30] { _ = try signer.take(tag) }
            signature = Data(try signer.take(4))
            var attribute = DER(try DER.single(0x30, DER.single(0xa1, signer.bytes)))
            _ = try attribute.take(6)
            token = Data(try DER.single(0x31, attribute.bytes))
            guard (256...512).contains(signature.count), !token.isEmpty,
                  token.count <= PeerTimestamp.maxTokenBytes else { throw Failure.envelope }
        }
    }
}
