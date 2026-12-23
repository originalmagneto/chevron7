// SPDX-License-Identifier: EUPL-1.2
// Based on the two-part guest invitation from Experiments/PCAProbe.
import CryptoKit
import Foundation

enum RemoteProblem: Error { case malformed, expired, mismatch, untrusted }

/// Links, keys and certificates must never reach a log through string interpolation or a dump.
protocol RemoteRedacted: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}
extension RemoteRedacted {
    public var description: String { "Remote(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Two links for two channels. Neither one alone reveals where to connect or authenticates anyone.
/// Together they prove possession of both messages. They never prove who opened them.
public struct RemoteLinks: Equatable, Sendable, RemoteRedacted {
    public let mail: URL
    public let sms: URL
    public let expires: Date
}

/// The sender's half of one invitation. It stays in memory and serves a single session.
struct RemoteInvitation: Sendable, RemoteRedacted {
    static let lifetime: UInt64 = 15 * 60

    let links: RemoteLinks
    let id: Data
    let room: Data
    let senderKey: Curve25519.Signing.PrivateKey
    let signerPublicKey: Data

    static func issue(now: Date = Date()) throws -> RemoteInvitation {
        guard let start = UInt64(exactly: now.timeIntervalSince1970.rounded(.down)) else { throw RemoteProblem.malformed }
        let id = RemoteBytes.random(16), room = RemoteBytes.random(16)
        let header = id + RemoteBytes.word(start) + RemoteBytes.word(start + lifetime)
        let expires = try RemotePart.expiry(of: header, now: now)
        let sender = Curve25519.Signing.PrivateKey(), signer = Curve25519.Signing.PrivateKey()
        let key = SymmetricKey(size: .bits256)
        let secret = room + sender.publicKey.rawRepresentation + signer.rawRepresentation
        guard let sealed = try AES.GCM.seal(secret, using: key,
                                            authenticating: RemotePart.domain + header).combined else {
            throw RemoteProblem.malformed
        }
        let links = RemoteLinks(
            mail: try RemotePart.url(isMail: true, header + sealed),
            sms: try RemotePart.url(isMail: false, header + key.withUnsafeBytes { Data($0) }),
            expires: expires)
        return RemoteInvitation(links: links, id: id, room: room, senderKey: sender,
                                signerPublicKey: signer.publicKey.rawRepresentation)
    }
}

/// One received link. Holding it starts nothing.
public struct RemotePart: Equatable, Sendable, RemoteRedacted {
    public let isMail: Bool
    public let expires: Date
    fileprivate let header: Data
    fileprivate let body: Data

    static let domain = Data("Chevron7 remote signing invitation v1\0".utf8)
    // A custom scheme is for development builds. Any app can claim it, so a public
    // release needs Universal Links before these prefixes leave a test device.
    private static let mailPrefix = "chevron7://invite/v1/mail/"
    private static let smsPrefix = "chevron7://invite/v1/sms/"
    private static let headerSize = 32 // identifier[16], start[8], end[8]
    fileprivate static let secretSize = 16 + 32 + 32 // room, sender public key, signer private key
    private static let sealedSize = 12 + secretSize + 16

    /// A routing hint only. A recognized prefix never authorizes a connection.
    public static func recognizes(_ url: URL) -> Bool {
        [mailPrefix, smsPrefix].contains { url.absoluteString.hasPrefix($0) }
    }

    public init(_ url: URL, now: Date = Date()) throws {
        let text = url.absoluteString
        isMail = text.hasPrefix(Self.mailPrefix)
        let prefix = isMail ? Self.mailPrefix : Self.smsPrefix
        let size = Self.headerSize + (isMail ? Self.sealedSize : 32)
        // Match the exact spelling. No aliases, percent escapes, queries or fragments.
        guard url.baseURL == nil, text.hasPrefix(prefix),
              text.utf8.count == prefix.utf8.count + (size * 8 + 5) / 6,
              let raw = RemoteBytes.decode(String(text.dropFirst(prefix.count))), raw.count == size else {
            throw RemoteProblem.malformed
        }
        header = Data(raw.prefix(Self.headerSize))
        body = Data(raw.dropFirst(Self.headerSize))
        expires = try Self.expiry(of: header, now: now)
    }

    fileprivate static func url(isMail: Bool, _ bytes: Data) throws -> URL {
        guard let url = URL(string: (isMail ? mailPrefix : smsPrefix) + RemoteBytes.encode(bytes)) else {
            throw RemoteProblem.malformed
        }
        return url
    }

    fileprivate static func expiry(of header: Data, now: Date) throws -> Date {
        let start = RemoteBytes.number(header.dropFirst(16).prefix(8)), end = RemoteBytes.number(header.suffix(8))
        guard header.count == headerSize, end > start, end - start <= RemoteInvitation.lifetime else {
            throw RemoteProblem.malformed
        }
        let expires = Date(timeIntervalSince1970: TimeInterval(end))
        // Phone and Mac clocks differ a little. Tolerate a link from the near future only.
        guard now < expires, Date(timeIntervalSince1970: TimeInterval(start)) <= now.addingTimeInterval(120) else {
            throw RemoteProblem.expired
        }
        return expires
    }
}

/// The recipient's half, available only after both links are present and authenticate each other.
public struct RemoteTicket: Sendable, RemoteRedacted {
    public let expires: Date
    let id: Data
    let room: Data
    let senderPublicKey: Data
    let signerKey: Curve25519.Signing.PrivateKey

    public init(_ a: RemotePart, _ b: RemotePart, now: Date = Date()) throws {
        guard a.isMail != b.isMail, a.header == b.header else { throw RemoteProblem.mismatch }
        let mail = a.isMail ? a : b, sms = a.isMail ? b : a
        expires = try RemotePart.expiry(of: mail.header, now: now)
        guard let box = try? AES.GCM.SealedBox(combined: mail.body),
              let secret = try? AES.GCM.open(box, using: SymmetricKey(data: sms.body),
                                             authenticating: RemotePart.domain + mail.header),
              secret.count == RemotePart.secretSize,
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret.suffix(32)) else {
            throw RemoteProblem.untrusted
        }
        id = Data(mail.header.prefix(16))
        room = Data(secret.prefix(16))
        senderPublicKey = Data(secret.dropFirst(16).prefix(32))
        signerKey = key
        guard key.publicKey.rawRepresentation != senderPublicKey else { throw RemoteProblem.untrusted }
    }

    func owns(_ part: RemotePart) -> Bool { part.header.prefix(16) == id }
}

enum RemoteBytes {
    static func random(_ count: Int) -> Data {
        SymmetricKey(size: .init(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    static func word(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    static func number(_ bytes: Data) -> UInt64 { bytes.reduce(0) { ($0 << 8) | UInt64($1) } }

    static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Canonical base64url without padding. Every other spelling of the same bytes is refused.
    static func decode(_ text: String) -> Data? {
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - text.utf8.count % 4) % 4)
        guard let bytes = Data(base64Encoded: standard + padding), encode(bytes) == text else { return nil }
        return bytes
    }
}
