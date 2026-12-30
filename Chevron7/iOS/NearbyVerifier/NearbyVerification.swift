import Foundation

/// Only accepts what this version of Chevron7 writes: the canonical PDF revision or the whole container.
enum NearbyVerification {
    enum Failure: Error { case input, envelope, restricted, otherPerson, evidence }

    static let maxOriginal = 32 * 1024 * 1024
    static let maxSigned = 34 * 1024 * 1024

    /// The same decision the iPhone makes before it shows the document. Every
    /// existing signature must match its own revision before another is added.
    static func preflight(_ original: Data) throws {
        guard try PDFReview.prepare(original).maySign else { throw Failure.restricted }
    }

    /// The access certificate already verified for this request. Its holder and the holder of the
    /// signing certificate must carry the same name, otherwise somebody else signed the document.
    static func verify(original: Data, signed: Data, access: Data, list: Data) async throws {
        let signer = try await verify(original: original, signed: signed, list: list)
        guard let expected = PeerCMS.commonName(access), PeerCMS.commonName(signer) == expected else {
            throw Failure.otherPerson
        }
    }

    /// Returns the signing certificate of the verified revision. `list` is the Sectigo revocation list
    /// that the Mac app downloaded, possibly empty. The iPad passes nil and uses its own.
    /// `Failure.evidence` says nothing against the document, only that the Sectigo stamp could not be checked.
    @discardableResult
    static func verify(original: Data, signed: Data, list: Data? = nil) async throws -> Data {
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
        switch TimestampService(token: fields.token) {
        case .sectigo:
            do {
                if let list { try SectigoTimestamp.use(list) } else { try await SectigoTimestamp.prepare() }
            } catch { throw Failure.evidence }
        case .bosa: try await LocalTimestampTrust.prepare()
        case nil: throw Failure.envelope
        }
        let rebuilt = try plan.localEnvelope(signature: fields.signature, token: fields.token)
        guard rebuilt == revision.cms else { throw Failure.envelope }
        return leaf
    }

    // MARK: Container

    /// The iPhone's own rules for .asice and .sce, so a refusal is known before the document leaves. No network.
    static func restriction(_ original: Data) throws -> Restriction? {
        let container = try SignedContainer(original)
        return ContainerSignature.restriction(container) ?? ContainedPreview.restriction(container)
    }

    /// Accepts only the original with one new signature of an eID card over every file and its Sectigo time stamp.
    /// `list` as above.
    static func verify(container original: Data, signed: Data, list: Data? = nil) async throws -> (leaf: Data, stamped: Date) {
        guard (1...maxOriginal).contains(original.count),
              signed.count > original.count, signed.count <= maxSigned else { throw Failure.input }
        guard try restriction(original) == nil else { throw Failure.restricted }
        let returned = try ContainerSignature.returned(signed, for: original), plan = returned.plan
        // The claimed time is compared with the stamp below. Here the gate only reads what the card signed.
        try ContainerGate.check(plan.signingInput, properties: plan.properties, files: plan.files, leaf: returned.leaf, now: returned.time)
        _ = try PeerQualifiedCertificate.check(leaf: returned.leaf, issuer: returned.issuer)
        guard TimestampService(token: returned.token) == .sectigo else { throw Failure.envelope }
        do {
            if let list { try SectigoTimestamp.use(list) } else { try await SectigoTimestamp.prepare() }
        } catch { throw Failure.evidence }
        let stamped = try TimestampService.verify(returned.token, imprint: returned.imprint)
        // The phone accepts its own stamp up to 90 seconds in the past of its clock.
        guard (-1_800...120).contains(returned.time.timeIntervalSince(stamped)) else { throw Failure.envelope }
        return (returned.leaf, stamped)
    }

    // MARK: Portal

    /// The iPhone's own check of a page's PDF. It goes into a new container, so its own signatures do not matter.
    static func portalPreflight(_ document: Data) throws { try LocalPDF.checkInspectionSafety(document) }

    /// Accepts only a new container with this PDF under this name and one signature of an eID card without a time
    /// stamp. Nothing but the claimed time says when it was signed, so it must be close to `now`.
    @discardableResult
    static func verify(portal document: Data, named name: String, signed: Data, now: Date = Date()) throws -> Data {
        try verify(portal: [ContainerSignature.NewFile(name: name, type: "application/pdf", data: document)], signed: signed, now: now)
    }

    /// The same for a form or several documents.
    @discardableResult
    static func verify(portal files: [ContainerSignature.NewFile], signed: Data, now: Date = Date()) throws -> Data {
        let size = files.reduce(0) { $0 + $1.data.count }
        guard (1...maxOriginal).contains(size), signed.count > size, signed.count <= maxSigned else { throw Failure.input }
        for file in files where file.type == "application/pdf" { try portalPreflight(file.data) }
        let returned = try ContainerSignature.returned(signed, forPortal: files), plan = returned.plan
        try ContainerGate.check(plan.signingInput, properties: plan.properties, files: plan.files, leaf: returned.leaf, now: returned.time)
        _ = try PeerQualifiedCertificate.check(leaf: returned.leaf, issuer: returned.issuer)
        guard abs(returned.time.timeIntervalSince(now)) <= 1_800 else { throw Failure.envelope }
        return returned.leaf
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
