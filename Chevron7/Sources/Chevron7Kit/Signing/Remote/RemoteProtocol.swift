// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation

/// The access certificate and its signature over one fresh challenge. This proves use of a card,
/// not that its holder is the intended recipient. The sender decides that.
public struct RemoteProof: Equatable, Sendable, RemoteRedacted {
    public let leaf: Data
    public let signature: Data

    static let maxSize = 16 * 1024

    func encoded() throws -> Data {
        guard (1...Self.maxSize - 514).contains(leaf.count), (256...512).contains(signature.count) else {
            throw RemoteProblem.malformed
        }
        return Data([UInt8(leaf.count >> 8), UInt8(leaf.count & 255)]) + leaf + signature
    }

    init(leaf: Data, signature: Data) {
        self.leaf = leaf
        self.signature = signature
    }

    init(decoding bytes: Data) throws {
        let count = Int(RemoteBytes.number(bytes.prefix(2)))
        guard bytes.count > count + 2 else { throw RemoteProblem.malformed }
        self.init(leaf: Data(bytes.dropFirst(2).prefix(count)), signature: Data(bytes.dropFirst(2 + count)))
        guard try encoded() == bytes else { throw RemoteProblem.malformed }
    }
}

/// The holder of a verified access certificate, for the sender to compare with the recipient.
public struct RemotePerson: Equatable, Sendable, RemoteRedacted {
    public let name: String
    /// The public access certificate. The returned signature must name the same person.
    public let certificate: Data
}

public enum RemoteFailure: Equatable, Sendable {
    case cancelled, declined, disconnected, untrusted, expired, access

    /// Once the document left the Mac, no lost message can prove that nobody signed it.
    public func message(released: Bool) -> String {
        let text = switch self {
        case .cancelled: "Podpis na diaľku bol zrušený."
        case .declined: "Druhá strana požiadavku odmietla."
        case .disconnected: "Spojenie sa prerušilo."
        case .untrusted: "Údaje spojenia nesedia. Prenos sa zastavil."
        case .expired: "Čas na dokončenie uplynul."
        case .access: "Odpoveď občianskeho preukazu sa nepodarilo overiť. Dokument nebol sprístupnený."
        }
        return released ? text + " Podpis neopakujte, kým si výsledok neoveríte s druhou stranou." : text
    }
}

/// How long each stage may wait. Nothing is retried after a deadline.
public struct RemoteLimits: Sendable {
    /// Connected and proving, including reading the card.
    var proof: Duration = .seconds(300)
    /// The sender compares the name with the recipient.
    var decision: Duration = .seconds(900)
    /// The recipient reads and signs. Includes the transfer in both directions.
    var signing: Duration = .seconds(1800)
    /// Checking and saving the returned file.
    var finish: Duration = .seconds(180)

    public init() {}
}

enum RemoteProtocol {
    static let nonceSize = 32

    /// Each side signs the session with its key from the invitation. The relay has neither key.
    static func hello(_ role: RemoteChannel.Role, id: Data, binding: Data) -> Data {
        Data("Chevron7 remote \(role == .sender ? "sender" : "signer") v1\0".utf8) + id + binding
    }

    static func validHello(_ role: RemoteChannel.Role, id: Data, binding: Data, signature: Data, key: Data) -> Bool {
        guard signature.count == 64, binding.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { return false }
        return key.isValidSignature(signature, for: hello(role, id: id, binding: binding))
    }

    /// Binds the document without disclosing its digest, which could confirm a guessed file
    /// to somebody the sender has not approved yet.
    static func commitment(salt: Data, document: Data) -> Data {
        Data(SHA256.hash(data: Data("Chevron7 remote document v1\0".utf8) + salt + SHA256.hash(data: document)))
    }

    /// What the card signs. Useless for another document, invitation, connection or certificate.
    static func access(id: Data, binding: Data, sender: Data, signer: Data, nonce: Data,
                       commitment: Data, leaf: Data) throws -> Data {
        guard id.count == 16, [binding, sender, signer, nonce, commitment].allSatisfy({ $0.count == 32 }),
              !leaf.isEmpty else { throw RemoteProblem.malformed }
        return Data("Chevron7 remote document access v1\0".utf8) + id + binding + sender + signer + nonce
            + commitment + SHA256.hash(data: leaf)
    }
}
