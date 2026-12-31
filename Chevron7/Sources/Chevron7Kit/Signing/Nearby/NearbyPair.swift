// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation
import Security

/// The device that sends a document to the iPhone. The iPhone remembers one of each kind.
/// Separate services and Keychain items keep a search for one from ever meeting the other.
public enum NearbyDesk: Sendable, CaseIterable {
    case mac, pad

    /// Every value must also be listed in NSBonjourServices of the phone app.
    var service: String { self == .mac ? "_c7sign._tcp" : "_c7pad._tcp" }
    var account: String { self == .mac ? "personal-pdf" : "personal-pad" }

    public var name: String { self == .mac ? "Mac" : "iPad" }
    public var from: String { self == .mac ? "z Macu" : "z iPadu" }
    public var with: String { self == .mac ? "s Macom" : "s iPadom" }
    public var of: String { self == .mac ? "Macu" : "iPadu" }
    public var symbol: String { self == .mac ? "laptopcomputer" : "ipad" }
    public var on: String { self == .mac ? "na Macu" : "na iPade" }
}

/// One local peer only. Installation and tests never pre-seed a shared secret.
@MainActor
public protocol NearbyPairStore {
    func load() throws -> Data?
    func remember(_ key: Data) throws
    func forget() throws
}

public struct NearbyPairKeychain: NearbyPairStore {
    private let desk: NearbyDesk
    public init(_ desk: NearbyDesk = .mac) { self.desk = desk }

    // Local Mac test builds have their own bundle ID and must never reuse the
    // installed app's device pairing. Keep the existing iPhone service stable.
    private var service: String {
        #if os(macOS)
        if let identifier = Bundle.main.bundleIdentifier {
            return identifier + ".nearby.v1"
        }
        #endif
        return "app.slovensko.chevron7.nearby.v1"
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: service,
         kSecAttrAccount: desk.account,
         kSecAttrSynchronizable: false]
    }

    public func load() throws -> Data? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count == 32 else {
            throw NearbyProblem.storage
        }
        return bytes
    }

    public func remember(_ key: Data) throws {
        guard key.count == 32 else { throw NearbyProblem.storage }
        var request = query
        request[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        request[kSecValueData] = key
        // Never silently replace a trusted peer.
        guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else { throw NearbyProblem.storage }
    }

    public func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NearbyProblem.storage }
    }
}

enum NearbyProblem: Error { case storage, invalid }

enum NearbyPair {
    static func random() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    // Neither service names nor first-use bootstrap material authenticate a device.
    // Paired services rotate and can only be recognized by a holder of the secret.
    static func name(key: Data?, id: UUID = UUID()) -> String {
        let prefix = "C7-" + id.uuidString
        guard let key else { return prefix }
        let tag = HMAC<SHA256>.authenticationCode(for: Data(prefix.utf8), using: SymmetricKey(data: key))
        return prefix + "-" + tag.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// The phone's name also says what it can do. UUID version 8 leaves its bytes to the application,
    /// so older desks read the name as before. Older phones advertise version 4.
    /// Bit 0 says that it also takes .asice and .sce. Bit 1 says that it understands a pairing without a document.
    /// Bit 2, value 4, says that it signs a PDF for a state portal, see NearbyPortal.
    static let portals: UInt8 = 4
    /// Bit 3, value 8, says that it takes a page's whole request: a form or several documents.
    static let requests: UInt8 = 8
    static func flagged(_ flags: UInt8) -> UUID {
        var id = UUID().uuid
        id.6 = 0x80 | (id.6 & 0x0f)
        id.7 = flags
        return UUID(uuid: id)
    }

    static func flags(_ serviceName: String) -> UInt8? {
        guard let id = UUID(uuidString: String(serviceName.dropFirst(3).prefix(36)))?.uuid,
              id.6 >> 4 == 8 else { return nil }
        return id.7
    }

    enum Choice: Equatable { case wait, outdated, crowded, connect(String) }

    /// Which of the valid names to call. A container or a portal request goes only to a phone that says
    /// it takes one, so an older phone never sees it.
    static func choice(_ names: [String], tried: Set<String>, paired: Bool, needs: UInt8) -> Choice {
        // Only the paired iPhone can derive a matching name. Before pairing, two services
        // may belong to two people.
        guard paired || names.count < 2 else { return .crowded }
        func takes(_ name: String) -> Bool { (flags(name) ?? 0) & needs == needs }
        let able = names.filter(takes)
        if let name = able.first(where: { !tried.contains($0) }) ?? able.first { return .connect(name) }
        return names.isEmpty || tried.contains(where: takes) ? .wait : .outdated
    }

    static func secret(for serviceName: String, key: Data?) -> Data? {
        guard let id = UUID(uuidString: String(serviceName.dropFirst(3).prefix(36))),
              name(key: key, id: id) == serviceName else { return nil }
        let info = Data(("Chevron7 nearby PDF TLS v1/" + serviceName).utf8)
        if let key { return Data(HMAC<SHA256>.authenticationCode(for: info, using: SymmetricKey(data: key))) }
        return Data(SHA256.hash(data: info))
    }

    static func commitment(_ mac: Data, binding: Data) -> Data {
        Data(SHA256.hash(data: Data("Chevron7 nearby commit v1".utf8) + binding + mac))
    }

    /// The Mac commits before learning the phone nonce. Neither endpoint can
    /// search for matching display digits after seeing its peer's contribution.
    static func derive(mac: Data, phone: Data, binding: Data, commitment: Data) throws -> (code: String, key: Data) {
        guard mac.count == 32, phone.count == 32, binding.count == 32, mac != phone,
              Self.commitment(mac, binding: binding) == commitment else { throw NearbyProblem.invalid }
        let shared = SymmetricKey(data: binding)
        let transcript = mac + phone
        let digits = HMAC<SHA256>.authenticationCode(for: Data("Chevron7 compare v1".utf8) + transcript, using: shared)
        let value = digits.prefix(8).reduce(UInt64.zero) { ($0 << 8) | UInt64($1) } % 1_000_000
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: shared, salt: transcript,
                                         info: Data("Chevron7 remember v1".utf8), outputByteCount: 32)
        return (String(format: "%06d", Int(value)), key.withUnsafeBytes { Data($0) })
    }
}

/// A page on the desk that asked for a signature. The desk takes both hosts from its browser, never from the page,
/// and the phone shows them before the card.
public struct NearbyPortal: Equatable, Sendable {
    public let host: String
    /// The page in the address bar, only when a frame of another host asked.
    public let topHost: String?

    public init(host: String, topHost: String? = nil) {
        self.host = host
        self.topHost = topHost == host ? nil : topHost
    }
}

/// Each connection carries just one unsigned file, its signed return and a receipt.
/// Keep the document name off Bonjour and ignore any path offered by the peer.
enum NearbyPayload {
    static let maxOriginal = 32 * 1_048_576
    static let maxSigned = 34 * 1_048_576
    static let containers = ["asice", "sce"]
    /// What the person's own devices exchange. Remote signing keeps the default.
    static let kinds = ["pdf"] + containers

    static func document(name: String, bytes: Data, extensions: [String] = ["pdf"]) throws -> Data {
        guard (1...maxOriginal).contains(bytes.count), name.utf8.count <= 255,
              extensions.contains(where: { name.lowercased().hasSuffix("." + $0) && name.utf8.count > $0.utf8.count + 1 }), !name.contains("/"), !name.contains("\\"),
              !name.contains(":"), !name.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
              }) else { throw NearbyProblem.invalid }
        return Data([UInt8(name.utf8.count)]) + Data(name.utf8) + bytes
    }

    static func unpack(_ payload: Data, extensions: [String] = ["pdf"]) throws -> (String, Data) {
        guard let first = payload.first, payload.count > Int(first) + 1,
              let name = String(data: payload.dropFirst().prefix(Int(first)), encoding: .utf8) else {
            throw NearbyProblem.invalid
        }
        let original = Data(payload.dropFirst(Int(first) + 1))
        guard try document(name: name, bytes: original, extensions: extensions) == payload else { throw NearbyProblem.invalid }
        return (name, original)
    }

    /// The only kind of signature a portal request can ask for: XAdES Baseline B in a new ASiC-E, without a time stamp.
    static let portalProfile: UInt8 = 1
    /// The profile and two hosts with their lengths come before the document.
    static let maxPortalHeader = 3 + 2 * 253

    static func portal(_ portal: NearbyPortal, name: String, bytes: Data) throws -> Data {
        try header(portal) + document(name: name, bytes: bytes)
    }

    /// The request exactly as the page wrote it, so that the phone checks and prepares it by itself.
    static func request(_ portal: NearbyPortal, bytes: Data) throws -> Data {
        guard (1...maxOriginal).contains(bytes.count) else { throw NearbyProblem.invalid }
        return try header(portal) + bytes
    }

    private static func header(_ portal: NearbyPortal) throws -> Data {
        guard isHost(portal.host), portal.topHost.map({ isHost($0) && $0 != portal.host }) ?? true else { throw NearbyProblem.invalid }
        var header = Data([portalProfile])
        for host in [portal.host, portal.topHost ?? ""] {
            header.append(UInt8(host.utf8.count))
            header.append(Data(host.utf8))
        }
        return header
    }

    static func unpackPortal(_ payload: Data) throws -> (NearbyPortal, String, Data) {
        let (page, rest) = try unpackHeader(payload)
        let (name, bytes) = try unpack(rest)
        return (page, name, bytes)
    }

    static func unpackRequest(_ payload: Data) throws -> (NearbyPortal, Data) {
        let (page, bytes) = try unpackHeader(payload)
        guard (1...maxOriginal).contains(bytes.count) else { throw NearbyProblem.invalid }
        return (page, bytes)
    }

    private static func unpackHeader(_ payload: Data) throws -> (NearbyPortal, Data) {
        var rest = payload[...]
        guard rest.popFirst() == portalProfile else { throw NearbyProblem.invalid }
        func host() throws -> String {
            guard let count = rest.popFirst(), rest.count >= Int(count),
                  let text = String(data: Data(rest.prefix(Int(count))), encoding: .utf8) else { throw NearbyProblem.invalid }
            rest = rest.dropFirst(Int(count))
            return text
        }
        let (page, top) = (try host(), try host())
        guard isHost(page), top.isEmpty || isHost(top) && top != page else { throw NearbyProblem.invalid }
        return (NearbyPortal(host: page, topHost: top.isEmpty ? nil : top), Data(rest))
    }

    /// As a browser writes it: lower case, an international name in its ASCII form.
    private static func isHost(_ text: String) -> Bool {
        (1...253).contains(text.utf8.count) && text.utf8.allSatisfy {
            (0x61...0x7a).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2d || $0 == 0x2e
        }
    }
}
