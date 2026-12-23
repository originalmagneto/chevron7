import CryptoKit
import Foundation
import os

/// Separate from the paired device experiment. Only the two authenticated BOSA
/// identities in PeerTimestamp are eligible, and never past the earlier TL expiry.
enum LocalTimestampTrust {
    enum Failure: Error { case unavailable, authority, profile, outdated, revocation, expiredLists }

    // Intersection of signed EU LOTL 399 and BE 85. See Experiments/PCAProbe/CryptoTests/TrustBOSA.md.
    static let lists = Date(timeIntervalSince1970: 1_797_375_600)..<Date(timeIntervalSince1970: 1_811_332_251)
    private static let evidence = OSAllocatedUnfairLock(initialState:
        Date(timeIntervalSince1970: 1_797_412_787)..<Date(timeIntervalSince1970: 1_798_017_586))

    static func valid(at date: Date) -> Bool {
        lists.contains(date) && evidence.withLock { $0.contains(date) }
    }

    /// Called only when the user requests time evidence. Do not fetch any
    /// document, digest, card data or arbitrary URL during the refresh.
    static func prepare() async throws {
        try Task.checkCancellation()
        let now = Date()
        guard lists.contains(now) else { throw Failure.expiredLists }
        if valid(at: now) { return }
        try await refresh()
    }

    static func refresh() async throws {
        guard lists.contains(Date()) else { throw Failure.expiredLists }
        async let root = download(.root)
        async let issuer = download(.issuer)
        let pair = try await (root, issuer)
        try Task.checkCancellation()
        let fresh = try interval(root: pair.0, issuer: pair.1, at: Date())
        evidence.withLock { current in
            if !current.contains(Date()) || fresh.upperBound > current.upperBound { current = fresh }
        }
        guard valid(at: Date()) else { throw Failure.outdated }
    }

    static func interval(root: Data, issuer: Data, at now: Date) throws -> Range<Date> {
        guard lists.contains(now) else { throw Failure.expiredLists }
        let rootWindow = try BOSARevocationList.root.check(root, at: now)
        let issuerWindow = try BOSARevocationList.issuer.check(issuer, at: now)
        let from = max(lists.lowerBound, rootWindow.lowerBound, issuerWindow.lowerBound)
        let until = min(lists.upperBound, rootWindow.upperBound, issuerWindow.upperBound)
        guard from <= now, now < until else { throw Failure.outdated }
        return from..<until
    }

    private final class Direct: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func download(_ authority: BOSARevocationList) async throws -> Data {
        guard let url = URL(string: authority.url) else { throw Failure.unavailable }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: Direct(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (bytes, result) = try await session.bytes(for: request)
        guard let response = result as? HTTPURLResponse, response.statusCode == 200,
              response.url == url, response.expectedContentLength <= BOSARevocationList.limit
        else { throw Failure.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < BOSARevocationList.limit else { throw Failure.unavailable }
            data.append(byte)
        }
        return data
    }
}

/// Strict DER profile of direct, complete, currently empty BOSA v2 CRLs.
/// Any revocation or unfamiliar extension requires review before reuse.
struct BOSARevocationList {
    typealias Failure = LocalTimestampTrust.Failure
    static let limit = 16_384

    // X9.63 P-384 keys from the exact DER authorities pinned in PeerTimestamp.
    // The name digests cover the issuer SEQUENCE contents. Only these two
    // authorities and a specific CRL scope are accepted. No AIA/CDP discovery.
    static let root = Self(
        url: "https://crl.eidpki.belgium.be/eid/brca6.crl",
        point: "BHnfYBFotWw9J/k/P35vkTFrGkJ7yIYaQOCRtSUYzS6VuvRipsq9rsSg4Bj5gvlkmzxLQoiy5A1zR/a+AjzFzI9AeB4JotzDQ7O+Z8Id/84w4ijMQqApoArqke9oFc/S2A==",
        nameHash: "WHeEi7EC+wVd3kjTc0buE2LQGy2d5hpxsAjl9AH2HZQ=",
        keyID: "LqCIsAsNYonsHT/Un8ySRI5IaUY=",
        firstNumber: 12, firstDate: 1_794_912_110, lifetime: 366 * 86_400,
        initialHash: "qE0T4/mq6lQw/dIWg+r48zv+imVDL+yWMI067UMaNEQ=")

    static let issuer = Self(
        url: "https://crl.eidpki.belgium.be/ts/tsca202101.crl",
        point: "BOocw9zvLsiNpQqEgGzs7vXEC0tj0OreDXNzwIfAeNtJj+ptly68dQZKi3Cs1LYziu3xjBi7lKgMeJB2Ut1AEKvrYUj2cCYOlPHOlf4QjM51FNnGMfiRAIH0K0aaB9udqA==",
        nameHash: "FjzFQegkOa6vo8iCQwO99JCLhr5t9+rngRjIN8t8Aps=",
        keyID: "4E4b03VNtYdOArb6qVpjzDyqmJk=",
        firstNumber: 427, firstDate: 1_797_412_787, lifetime: 7 * 86_400,
        initialHash: "rZmeSQoSlroaxuCMxAxQa9DoALaJL1MPZdTc+dMU2r8=")

    let url: String
    let point, nameHash, keyID: String
    let firstNumber: UInt64
    let firstDate, lifetime: TimeInterval
    let initialHash: String

    private static let algorithm = Data([6, 8, 0x2a, 0x86, 0x48, 0xce, 0x3d, 4, 3, 3])

    func check(_ crl: Data, at now: Date) throws -> Range<Date> {
        guard crl.count <= Self.limit, let keyBytes = Data(base64Encoded: point) else { throw Failure.authority }
        let key = try P384.Signing.PublicKey(x963Representation: keyBytes)
        let body = try DER.single(0x30, crl)
        var envelope = DER(body)
        var tbs = DER(try envelope.take(0x30))
        let encoded = body.prefix(body.count - envelope.bytes.count)
        guard try envelope.take(0x30) == Self.algorithm else { throw Failure.authority }
        let bits = try DER.single(3, envelope.bytes)
        guard bits.first == 0 else { throw Failure.authority }
        let signature = try P384.Signing.ECDSASignature(derRepresentation: bits.dropFirst())
        guard signature.derRepresentation == bits.dropFirst(),
              key.isValidSignature(signature, for: encoded) else { throw Failure.authority }
        guard try tbs.take(2) == Data([1]), try tbs.take(0x30) == Self.algorithm,
              try hash(tbs.take(0x30)) == nameHash else { throw Failure.profile }
        let from = try tbs.date()
        let until = try tbs.date()
        guard from.timeIntervalSince1970 >= firstDate, from <= now, now < until,
              until.timeIntervalSince(from) <= lifetime else { throw Failure.outdated }
        // A nonempty revokedCertificates sequence suspends this narrow profile.
        if tbs.bytes.first == 0x30 { throw Failure.revocation }
        var fields = DER(try DER.single(0x30, DER.single(0xa0, tbs.bytes)))
        let id = try field(&fields, oid: 35)
        guard try DER.single(0x80, DER.single(0x30, id)).base64EncodedString() == keyID else {
            throw Failure.authority
        }
        let number = try DER.single(2, field(&fields, oid: 20))
        guard (1...8).contains(number.count), let first = number.first, first < 128,
              first != 0 || (number.dropFirst().first ?? 0) >= 128 else { throw Failure.profile }
        let serial = number.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard serial > firstNumber || (serial == firstNumber && hash(crl) == initialHash) else {
            throw Failure.outdated
        }
        if !fields.bytes.isEmpty {
            // expiredCertsOnCRL. No delta, indirect or partitioned CRLs.
            var retention = DER(try field(&fields, oid: 60))
            guard retention.bytes.first == 0x18, try retention.date() <= from, retention.bytes.isEmpty
            else { throw Failure.profile }
        }
        guard fields.bytes.isEmpty else { throw Failure.profile }
        return from..<until
    }

    private func field(_ fields: inout DER, oid: UInt8) throws -> Data {
        var ext = DER(try fields.take(0x30))
        guard try ext.take(6) == Data([0x55, 0x1d, oid]) else { throw Failure.profile }
        return try DER.single(4, ext.bytes)
    }

    private func hash(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }
}
