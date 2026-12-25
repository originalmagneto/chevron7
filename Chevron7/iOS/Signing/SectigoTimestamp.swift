import CryptoKit
import Foundation
import os
import Security

/// The qualified time stamp from the same service as on the Mac. BOSA stays only for a PDF that
/// returns to a Mac or iPad which cannot check this one, see TimestampService.
/// Evidence and pins: Experiments/PCAProbe/CryptoTests/TrustSectigo.md.
enum SectigoTimestamp {
    enum Failure: Error {
        case expiredLists, evidence, revoked, transport, input, status, profile, imprint, nonce, clock, certificate, signature
    }

    /// One authenticated revocation list: when it applies and the serial numbers it withdraws.
    struct Evidence: Sendable {
        let window: Range<Date>
        let revoked: Set<Data>
    }

    // Intersection of signed EU LOTL 399 and Spanish list 192. The issuing CA is the listed
    // QTST service itself, so it is the anchor and needs no path to a root.
    static let lists = Date(timeIntervalSince1970: 1_797_904_800)..<Date(timeIntervalSince1970: 1_811_332_251)
    static let maxReply = 16 * 1024
    private static let evidence = OSAllocatedUnfairLock<Evidence?>(initialState: nil)
    private static let lastRequest = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    private static let authorityPin = "zQo+AKG9rjoVn6nj1w+OZk9WD9zhY1fL5EDtCw2IJE8=" // Time Stamping CA R35
    private static let authorityName = "cpk/4DHUd576G+42oBLIw4+GQ7mKfwtibnaGspKtQ8s="
    private static let authorityKeyID = "YQA/d9n/6jnSkaUcvp01x3hepGc="
    private static let authorityKey = "MIIBigKCAYEAgZeO5jhsxwfjN8ycrKIjxtzVgbWvyQzMocYVS/85S5vjCvMtA9C0jBiyJYc+mDabkwLMpJ66QMapqziqBSUX/qG5sfqhOAXZBCKRETDadCtXw8VNkhUTyU5tpkK6vDCfiWmkmZQvVaiovEdkKWu9NIRRiWwXVlWoNd7mPIpLg8Fzzd0uugSfqe4hMGET7PkMYK/3sdXdSExwgky4pNmZCu2JSMfSjODeWfNU8jZPzLcDXsA/JYlsuax/fBpjni8garSsB0sttvA9FQZZgdlThbueSAl8iItAh9r53RP/UUbjI8ldNYrXCctkLqUNdRt9lI7Gg/Z5ALbSDszPqNGUY91hAmpVogZqM+sRRi6I0n4C5hCcwMwi3Ayqu/wGPKC0SWD/Cb2WDUYErgnaBuxljg9iZlWQVN5yhyQCwXRN1/uex0xtPDlNrt8XI0OiF1KrSOAHcvX1fxKNNBgL31t4JjVE9TcH1kbTZmuXrKI9U5EtttQuKhZq/ArnovRMt0PLAgMBAAE="
    private static let firstList = (number: UInt64(0x09df), date: Date(timeIntervalSince1970: 1_797_997_580))

    private static let null = Data([5, 0])
    private static let sha256 = Data([6, 9, 0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 1])
    private static let sha384 = Data([6, 9, 0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 2])
    private static let pkcs = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1])
    private static let tstInfo = pkcs + [9, 16, 1, 4]
    static let policy = Data([4, 0, 0x8f, 0x67, 1, 1]) // 0.4.0.2023.1.1
    private static func rsa(_ kind: UInt8) -> Data { item(6, pkcs + [1, kind]) + null }

    // MARK: Service

    /// Fetch the public revocation list before the card is asked for anything.
    static func prepare() async throws {
        let now = Date()
        guard lists.contains(now) else { throw Failure.expiredLists }
        if current(at: now) != nil { return }
        // Sectigo serves its lists over HTTP only. The signature authenticates them.
        let list = try await fetch(URLRequest(url: URL(string: "http://crl.sectigo.com/SectigoQualifiedTimeStampingCAR35.crl")!), type: nil)
        try use(list)
    }

    /// Also takes a list that somebody else downloaded. Only its signature and dates count.
    static func use(_ list: Data, at now: Date = Date()) throws {
        let fresh = try revocation(list, at: now)
        evidence.withLock { $0 = fresh }
    }

    static func current(at date: Date) -> Evidence? {
        evidence.withLock { $0?.window.contains(date) == true ? $0 : nil }
    }

    /// The service receives the digest of one signature value. It never receives a file.
    static func issue(_ imprint: Data) async throws -> (token: Data, time: Date) {
        try await prepare()
        let turn = lastRequest.withLock { last in
            let next = turn(after: last, at: .now)
            last = next
            return next
        }
        try await Task.sleep(until: turn, clock: .continuous)
        var nonce = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        nonce[0] = UInt8.random(in: 1...127)
        var request = URLRequest(url: URL(string: "https://timestamp.sectigo.com/qualified")!)
        request.httpMethod = "POST"
        request.setValue("application/timestamp-query", forHTTPHeaderField: "Content-Type")
        request.setValue("application/timestamp-reply", forHTTPHeaderField: "Accept")
        request.httpBody = try query(imprint: imprint, nonce: nonce)
        let reply = try await fetch(request, type: "application/timestamp-reply"), now = Date()
        guard let evidence = current(at: now) else { throw Failure.evidence }
        return try response(reply, imprint: imprint, nonce: nonce, now: now, evidence: evidence)
    }

    /// The service asks for 15 seconds between requests.
    static func turn(after last: ContinuousClock.Instant?, at now: ContinuousClock.Instant) -> ContinuousClock.Instant {
        last.map { max(now, $0 + .seconds(15)) } ?? now
    }

    private final class Direct: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func fetch(_ source: URLRequest, type: String?) async throws -> Data {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: Direct(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = source
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (bytes, result) = try await session.bytes(for: request)
        guard let answer = result as? HTTPURLResponse, answer.statusCode == 200, answer.url == request.url,
              type == nil || answer.mimeType?.lowercased() == type,
              answer.expectedContentLength <= maxReply else { throw Failure.transport }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maxReply else { throw Failure.transport }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }

    // MARK: Revocation list

    /// A direct and complete v2 list of the pinned authority. Any other extension stops the check.
    static func revocation(_ list: Data, at now: Date) throws -> Evidence {
        guard lists.contains(now) else { throw Failure.expiredLists }
        guard list.count <= maxReply else { throw Failure.evidence }
        let body = try DER.single(0x30, list)
        var envelope = DER(body)
        var fields = DER(try envelope.take(0x30))
        let signed = body.prefix(body.count - envelope.bytes.count)
        guard try envelope.take(0x30) == rsa(11) else { throw Failure.evidence }
        try authorized(signed, DER.single(3, envelope.bytes), .rsaSignatureMessagePKCS1v15SHA256)
        guard try fields.take(2) == Data([1]), try fields.take(0x30) == rsa(11),
              try hash(fields.take(0x30)) == authorityName else { throw Failure.evidence }
        let from = try fields.date(), until = try fields.date()
        guard from >= firstList.date, from <= now, now < until, until.timeIntervalSince(from) <= 8 * 86_400
        else { throw Failure.evidence }
        let revoked = fields.bytes.first == 0x30 ? try serials(fields.take(0x30)) : []
        var extensions = DER(try DER.single(0x30, DER.single(0xa0, fields.bytes)))
        guard try DER.single(0x80, DER.single(0x30, plain(&extensions, 35))).base64EncodedString() == authorityKeyID
        else { throw Failure.evidence }
        let number = try DER.single(2, plain(&extensions, 20))
        guard positive(number, max: 8), number.reduce(UInt64(0), { $0 << 8 | UInt64($1) }) >= firstList.number
        else { throw Failure.evidence }
        if !extensions.bytes.isEmpty { // expiredCertsOnCRL
            var retention = DER(try plain(&extensions, 60))
            guard try retention.date() <= from, retention.bytes.isEmpty else { throw Failure.evidence }
        }
        guard extensions.bytes.isEmpty else { throw Failure.evidence }
        return Evidence(window: max(from, lists.lowerBound)..<min(until, lists.upperBound), revoked: revoked)
    }

    /// Every listed certificate counts as withdrawn, whatever the date or reason.
    static func serials(_ entries: Data) throws -> Set<Data> {
        var list = DER(entries), found = Set<Data>()
        while !list.bytes.isEmpty {
            var entry = DER(try list.take(0x30))
            found.insert(Data(try entry.take(2)))
            _ = try entry.date()
            if !entry.bytes.isEmpty { _ = try DER.single(0x30, entry.bytes) }
        }
        return found
    }

    /// A 2.5.29.x extension that must not be critical.
    private static func plain(_ fields: inout DER, _ id: UInt8) throws -> Data {
        var ext = DER(try fields.take(0x30))
        guard try ext.take(6) == Data([0x55, 0x1d, id]) else { throw Failure.evidence }
        return try DER.single(4, ext.bytes)
    }

    // MARK: Token

    static func query(imprint: Data, nonce: Data) throws -> Data {
        guard imprint.count == 32, nonce.count == 16, positive(nonce, max: 16) else { throw Failure.input }
        return item(0x30, item(2, Data([1])) + item(0x30, message(imprint)) + item(2, nonce) + Data([1, 1, 0xff]))
    }

    static func response(_ reply: Data, imprint: Data, nonce: Data, now: Date, evidence: Evidence) throws -> (token: Data, time: Date) {
        guard reply.count <= maxReply else { throw Failure.input }
        var result = DER(try DER.single(0x30, reply))
        guard try result.take(0x30) == Data([2, 1, 0]) else { throw Failure.status }
        let token = Data(result.bytes)
        return (token, try check(token, imprint: imprint, nonce: nonce, now: now, evidence: evidence))
    }

    /// For the device that did not ask for the stamp and does not know the nonce. The stamp may be
    /// up to 30 minutes old and older than the list, but the list must apply now.
    static func verify(_ token: Data, imprint: Data, now: Date, evidence: Evidence) throws -> Date {
        try check(token, imprint: imprint, nonce: nil, now: now, evidence: evidence)
    }

    static func check(_ token: Data, imprint: Data, nonce: Data?, now: Date, evidence: Evidence) throws -> Date {
        guard lists.contains(now) else { throw Failure.expiredLists }
        guard token.count <= maxReply, imprint.count == 32 else { throw Failure.input }
        var content = DER(try DER.single(0x30, token))
        guard try content.take(6) == pkcs + [7, 2] else { throw Failure.profile }
        var body = DER(try DER.single(0x30, DER.single(0xa0, content.bytes)))
        guard try body.take(2) == Data([3]), try body.take(0x31) == item(0x30, sha384 + null) else { throw Failure.profile }
        var inner = DER(try body.take(0x30))
        guard try inner.take(6) == tstInfo else { throw Failure.profile }
        let info = try DER.single(4, DER.single(0xa0, inner.bytes))
        var chain = DER(try body.take(0xa0))
        let unitBytes = item(0x30, try chain.take(0x30)), authority = item(0x30, try DER.single(0x30, chain.bytes))
        guard hash(authority) == authorityPin else { throw Failure.certificate }
        let signer = try DER.single(0x30, DER.single(0x31, body.bytes))

        let (time, name) = try stamp(info, imprint: imprint, nonce: nonce)
        guard (-10.0...(nonce == nil ? 1800.0 : 90.0)).contains(now.timeIntervalSince(time)) else { throw Failure.clock }
        guard lists.contains(time), evidence.window.contains(nonce == nil ? now : time) else { throw Failure.evidence }
        let unit = try certificate(unitBytes, at: time)
        guard name == unit.subject else { throw Failure.certificate }
        guard !evidence.revoked.contains(unit.serial) else { throw Failure.revoked }
        try checkSigner(signer, info: info, unit: unit)
        return time
    }

    private static func message(_ digest: Data) -> Data { item(0x30, sha256 + null) + item(4, digest) }

    private static func stamp(_ info: Data, imprint: Data, nonce: Data?) throws -> (Date, Data) {
        var fields = DER(try DER.single(0x30, info))
        guard try fields.take(2) == Data([1]), try fields.take(6) == policy else { throw Failure.profile }
        guard try fields.take(0x30) == message(imprint) else { throw Failure.imprint }
        guard positive(try fields.take(2), max: 21), fields.bytes.first == 0x18 else { throw Failure.profile }
        let time = try fields.date()
        guard try fields.take(0x30) == Data([2, 1, 1]) else { throw Failure.profile } // accuracy: one second
        let echoed = try fields.take(2)
        guard positive(echoed, max: 16), nonce == nil || nonce == echoed else { throw Failure.nonce }
        let name = try DER.single(0xa4, fields.take(0xa0))
        // qcStatements for a qualified time stamp. The service writes the default "not critical" explicitly.
        var statement = DER(try DER.single(0x30, DER.single(0xa1, fields.bytes)))
        guard try statement.take(6) == Data([0x2b, 6, 1, 5, 5, 7, 1, 3]) else { throw Failure.profile }
        if statement.bytes.first == 1 {
            guard try statement.take(1) == Data([0]) else { throw Failure.profile }
        }
        guard try DER.single(4, statement.bytes) == Data([0x30, 0x0b, 0x30, 9, 6, 7, 4, 0, 0x81, 0x97, 0x5e, 1, 1])
        else { throw Failure.profile }
        return (time, name)
    }

    private struct Unit { let encoded, serial, issuer, subject: Data, key: SecKey }

    /// A unit may be replaced by the service. The pinned authority must have issued it for time stamps only.
    private static func certificate(_ encoded: Data, at time: Date) throws -> Unit {
        let body = try DER.single(0x30, encoded)
        var envelope = DER(body)
        var fields = DER(try envelope.take(0x30))
        let signed = body.prefix(body.count - envelope.bytes.count)
        guard try envelope.take(0x30) == rsa(12) else { throw Failure.certificate }
        try authorized(signed, DER.single(3, envelope.bytes), .rsaSignatureMessagePKCS1v15SHA384)
        guard try fields.take(0xa0) == Data([2, 1, 2]) else { throw Failure.certificate }
        let serial = Data(try fields.take(2))
        guard try fields.take(0x30) == rsa(12) else { throw Failure.certificate }
        let issuer = Data(try fields.take(0x30))
        guard hash(issuer) == authorityName else { throw Failure.certificate }
        var validity = DER(try fields.take(0x30))
        guard try validity.date() <= time, try validity.date() >= time, validity.bytes.isEmpty else { throw Failure.certificate }
        let subject = item(0x30, try fields.take(0x30))
        _ = try fields.take(0x30)
        try checkUsage(DER.single(0x30, DER.single(0xa3, fields.bytes)))
        guard let certificate = SecCertificateCreateWithData(nil, encoded as CFData),
              let key = SecCertificateCopyKey(certificate), (384...512).contains(SecKeyGetBlockSize(key)),
              SecKeyIsAlgorithmSupported(key, .verify, .rsaSignatureMessagePKCS1v15SHA384) else { throw Failure.certificate }
        return Unit(encoded: encoded, serial: serial, issuer: issuer, subject: subject, key: key)
    }

    private static func checkUsage(_ encoded: Data) throws {
        var fields = DER(encoded), seen = Set<Data>()
        let purpose = Data([0x55, 0x1d, 0x25]), usage = Data([0x55, 0x1d, 0x0f]), basic = Data([0x55, 0x1d, 0x13])
        while !fields.bytes.isEmpty {
            var ext = DER(try fields.take(0x30))
            let id = Data(try ext.take(6)), critical = ext.bytes.first == 1
            if critical { guard try ext.take(1) == Data([0xff]) else { throw Failure.certificate } }
            let value = try DER.single(4, ext.bytes)
            guard seen.insert(id).inserted else { throw Failure.certificate }
            switch id {
            case purpose: guard critical, value == Data([0x30, 10, 6, 8, 0x2b, 6, 1, 5, 5, 7, 3, 8]) else { throw Failure.certificate }
            case usage: // digitalSignature, with or without nonRepudiation
                guard critical, value == Data([3, 2, 6, 0xc0]) || value == Data([3, 2, 7, 0x80]) else { throw Failure.certificate }
            case basic: guard value == Data([0x30, 0]) else { throw Failure.certificate }
            default: if critical { throw Failure.certificate }
            }
        }
        guard seen.isSuperset(of: [purpose, usage]) else { throw Failure.certificate }
    }

    private static func checkSigner(_ encoded: Data, info: Data, unit: Unit) throws {
        var signer = DER(encoded)
        guard try signer.take(2) == Data([1]),
              try signer.take(0x30) == item(0x30, unit.issuer) + item(2, unit.serial),
              try signer.take(0x30) == sha384 + null else { throw Failure.signature }
        let attributes = try signer.take(0xa0), algorithm = try signer.take(0x30)
        guard algorithm == rsa(1) || algorithm == rsa(12) else { throw Failure.signature }
        let signature = try DER.single(4, signer.bytes)
        guard SecKeyVerifySignature(unit.key, .rsaSignatureMessagePKCS1v15SHA384,
                                    item(0x31, attributes) as CFData, signature as CFData, nil) else { throw Failure.signature }
        var entries = DER(attributes), values: [Data: Data] = [:]
        while !entries.bytes.isEmpty {
            var entry = DER(try entries.take(0x30))
            let id = Data(try entry.take(6)), value = try DER.single(0x31, entry.bytes)
            guard values.updateValue(value, forKey: id) == nil else { throw Failure.signature }
        }
        // The service still names its certificate by SHA-1 (signingCertificate v1). The certificate itself
        // is already bound by its issuer, serial number and the authority's own signature.
        guard values[pkcs + [9, 3]] == item(6, tstInfo),
              values[pkcs + [9, 4]] == item(4, Data(SHA384.hash(data: info))),
              let named = values[pkcs + [9, 16, 2, 12]] else { throw Failure.signature }
        var first = DER(try DER.single(0x30, named))
        var certificates = DER(try first.take(0x30))
        var identity = DER(try certificates.take(0x30))
        guard try identity.take(4) == Data(Insecure.SHA1.hash(data: unit.encoded)) else { throw Failure.signature }
    }

    // MARK: Helpers

    private static func authorized(_ message: Data, _ bits: Data, _ algorithm: SecKeyAlgorithm) throws {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard bits.first == 0, let bytes = Data(base64Encoded: authorityKey),
              let key = SecKeyCreateWithData(bytes as CFData, attributes, nil),
              SecKeyVerifySignature(key, algorithm, message as CFData, Data(bits.dropFirst()) as CFData, nil)
        else { throw Failure.certificate }
    }

    private static func positive(_ value: Data, max: Int) -> Bool {
        guard let first = value.first, value.count <= max, first < 128 else { return false }
        return first != 0 || (value.dropFirst().first ?? 0) >= 128
    }

    private static func hash(_ data: Data) -> String { Data(SHA256.hash(data: data)).base64EncodedString() }

    /// Bounded inputs only, always below 64 KiB.
    private static func item(_ tag: UInt8, _ body: Data) -> Data {
        let n = body.count
        let length: [UInt8] = n < 128 ? [UInt8(n)] : n < 256 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 255)]
        return Data([tag] + length) + body
    }
}
