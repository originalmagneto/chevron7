// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation
import Security

/// One local peer only. Installation and tests never pre-seed a shared secret.
@MainActor
public protocol NearbyPairStore {
    func load() throws -> Data?
    func remember(_ key: Data) throws
    func forget() throws
}

public struct NearbyPairKeychain: NearbyPairStore {
    public init() {}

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
         kSecAttrAccount: "personal-pdf",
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
    static let service = "_c7sign._tcp"

    static func random() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    // Neither service names nor first-use bootstrap material authenticate a device.
    // Paired services rotate and can only be recognized by a holder of the secret.
    static func name(key: Data?, id: UUID = UUID()) -> String {
        let prefix = "C7-" + id.uuidString
        guard let key else { return prefix }
        let tag = HMAC<SHA256>.authenticationCode(for: Data(prefix.utf8), using: SymmetricKey(data: key))
        return prefix + "-" + tag.prefix(10).map { String(format: "%02x", $0) }.joined()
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

/// Each connection carries just one unsigned file, its signed return and a receipt.
/// Keep the document name off Bonjour and ignore any path offered by the peer.
enum NearbyPayload {
    static let maxOriginal = 32 * 1_048_576
    static let maxSigned = 34 * 1_048_576
    static func document(name: String, bytes: Data) throws -> Data {
        guard (1...maxOriginal).contains(bytes.count), (5...255).contains(name.utf8.count),
              name.lowercased().hasSuffix(".pdf"), !name.contains("/"), !name.contains("\\"),
              !name.contains(":"), !name.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
              }) else { throw NearbyProblem.invalid }
        return Data([UInt8(name.utf8.count)]) + Data(name.utf8) + bytes
    }

    static func unpack(_ payload: Data) throws -> (String, Data) {
        guard let first = payload.first, payload.count > Int(first) + 1,
              let name = String(data: payload.dropFirst().prefix(Int(first)), encoding: .utf8) else {
            throw NearbyProblem.invalid
        }
        let original = Data(payload.dropFirst(Int(first) + 1))
        guard try document(name: name, bytes: original) == payload else { throw NearbyProblem.invalid }
        return (name, original)
    }
}
