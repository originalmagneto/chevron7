// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

public extension Sequence where Element == UInt8 {
    /// Hex of the bytes, two digits each, lowercase unless `uppercase` is set.
    /// Works on `Data`, arrays and CryptoKit digests (`SHA256.hash(data:).hexEncoded()`).
    /// `scripts/lint-single-hex-encoding.sh` rejects hand-written `%02x` encoders.
    func hexEncoded(uppercase: Bool = false) -> String {
        let digits = Array((uppercase ? "0123456789ABCDEF" : "0123456789abcdef").utf8)
        var encoded: [UInt8] = []
        encoded.reserveCapacity(underestimatedCount * 2)
        for byte in self {
            encoded.append(digits[Int(byte >> 4)])
            encoded.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: encoded, as: UTF8.self)
    }
}
