// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Identity
import Foundation

/// The signing certificates last read from an eID. The card shows them only after the BOK, so
/// without this every new launch and every reinserted card cost one more BOK entry before a
/// visual signature, just to learn the signer's name. It holds what every signature made with
/// the card shows anyway, never a BOK, PIN or key. The engine still signs only with the exact
/// serial, so another card is refused before it signs.
protocol RememberedSignerStoring: Sendable {
    func load() -> [SigningCertificate]
    func save(_ certificates: [SigningCertificate])
    func forget()
}

/// Remembers nothing: tests and callers that pass no store.
struct NoRememberedSigner: RememberedSignerStoring {
    func load() -> [SigningCertificate] { [] }
    func save(_ certificates: [SigningCertificate]) {}
    func forget() {}
}

final class DefaultsRememberedSignerStore: RememberedSignerStoring, @unchecked Sendable {
    static let storageKey = "\(ProductIdentity.bundleIdentifier).eidSigner.v1"

    private struct Entry: Codable {
        let serialNumber: String
        let displayName: String
        let issuer: String
        let validFrom: Date
        let validUntil: Date
        let certificateKey: String
        let holderKey: String
        let qualification: String?
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func load() -> [SigningCertificate] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries.map {
            SigningCertificate(serialNumber: $0.serialNumber, displayName: $0.displayName, issuer: $0.issuer,
                               validFrom: $0.validFrom, validUntil: $0.validUntil,
                               certificateKey: $0.certificateKey, holderKey: $0.holderKey,
                               certificateQualification: $0.qualification)
        }
    }

    func save(_ certificates: [SigningCertificate]) {
        let entries = certificates.map {
            Entry(serialNumber: $0.serialNumber, displayName: $0.displayName, issuer: $0.issuer,
                  validFrom: $0.validFrom, validUntil: $0.validUntil, certificateKey: $0.certificateKey,
                  holderKey: $0.holderKey, qualification: $0.certificateQualification)
        }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.storageKey) }
    }

    func forget() {
        defaults.removeObject(forKey: Self.storageKey)
    }
}
