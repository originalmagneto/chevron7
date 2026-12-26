// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

public struct InputSignatureInspectionResult: Sendable, Equatable {
    public enum State: String, Sendable, Equatable, Hashable {
        case valid
        case invalid
        case unknown
        case unavailable
    }

    public let state: State
    public let signatures: [DocumentSignatureInfo]
    public let oldestQualifiedTimestamp: Date?
    public let detail: String

    public init(
        state: State,
        signatures: [DocumentSignatureInfo],
        oldestQualifiedTimestamp: Date?,
        detail: String
    ) {
        self.state = state
        self.signatures = signatures
        self.oldestQualifiedTimestamp = oldestQualifiedTimestamp
        self.detail = detail
    }

    public static func completed(signatures: [DocumentSignatureInfo]) -> Self {
        let state: State
        if signatures.contains(where: { $0.state == .invalid }) {
            state = .invalid
        } else if signatures.contains(where: {
            $0.state == .indeterminate || $0.state == .unknown
        }) {
            state = .unknown
        } else {
            state = .valid
        }

        let oldestTimestamp = signatures
            .filter { $0.state == .valid && $0.hasQualifiedTimestamp }
            .compactMap(\.signingTime)
            .min()

        return Self(
            state: state,
            signatures: signatures,
            oldestQualifiedTimestamp: oldestTimestamp,
            detail: "Kontrola vstupných elektronických podpisov bola dokončená.")
    }

    public static func unavailable(detail: String) -> Self {
        Self(
            state: .unavailable,
            signatures: [],
            oldestQualifiedTimestamp: nil,
            detail: detail.isEmpty
                ? "Overenie vstupných elektronických podpisov nie je dostupné."
                : detail)
    }
}

public struct InputSignatureVerificationService: Sendable {
    private let provider: any QualifiedSigningProviding

    public init(provider: any QualifiedSigningProviding) {
        self.provider = provider
    }

    public func inspect(inputURL: URL) async -> InputSignatureInspectionResult {
        let url = inputURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .unavailable(detail: "Vstupný dokument nie je dostupný.")
        }
        return await provider.inspectInputSignatures(in: url)
    }

    public static func structuralInspection(at inputURL: URL) -> InputSignatureInspectionResult {
        let url = inputURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              var data = try? Data(contentsOf: url),
              data.starts(with: Data("%PDF-".utf8)) else {
            return .unavailable(detail: "Vstupný dokument nie je dostupný alebo nie je platný PDF súbor.")
        }

        normalizePDFMarkers(in: &data)
        lazy var text = String(decoding: data, as: UTF8.self)
        func contains(_ marker: String) -> Bool {
            guard let match = data.range(of: Data(marker.utf8)) else { return false }
            // An adjacent Unicode scalar can join an ASCII marker into a grapheme.
            // In that case preserve String.contains semantics, including later matches.
            if (match.lowerBound > data.startIndex && data[match.lowerBound - 1] >= 128)
                || (match.upperBound < data.endIndex && data[match.upperBound] >= 128) {
                return text.contains(marker)
            }
            return true
        }

        if contains("/ObjStm") {
            return .unavailable(detail: "Štruktúra PDF obsahuje komprimované objekty bez bezpečného lokálneho overenia podpisu.")
        }

        let hasSignatureField = contains("/FT/Sig")
            || contains("/Type/Sig")
            || contains("/ByteRange[")
        guard hasSignatureField else {
            return .completed(signatures: [])
        }
        let signature = DocumentSignatureInfo(
            id: "structural-signature",
            signerDisplayName: "Neoverený podpis",
            format: "PDF",
            state: .unknown,
            detail: "V dokumente sa nachádza digitálny podpis, ale jeho kryptografické overenie nie je dostupné.")
        return .completed(signatures: [signature])
    }

    private static func normalizePDFMarkers(in data: inout Data) {
        func hexValue(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            case 65...70: byte - 55
            case 97...102: byte - 87
            default: nil
            }
        }

        // Both passes only shrink the local buffer. Strip PDF whitespace first,
        // then decode #xx exactly once, retaining any whitespace it produces.
        let length = data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            var compact = 0
            for byte in bytes {
                switch byte {
                case 0, 9, 10, 12, 13, 32: continue
                default:
                    bytes[compact] = byte
                    compact += 1
                }
            }

            var read = 0
            var written = 0
            while read < compact {
                if bytes[read] == 35, read + 2 < compact,
                   let high = hexValue(bytes[read + 1]),
                   let low = hexValue(bytes[read + 2]) {
                    bytes[written] = high * 16 + low
                    read += 3
                } else {
                    bytes[written] = bytes[read]
                    read += 1
                }
                written += 1
            }
            return written
        }
        data.count = length
    }
}
public enum SessionResultGuard {
    public static func accepts(
        resultFor: UUID,
        currentRecordID: UUID,
        taskIsCancelled: Bool
    ) -> Bool {
        resultFor == currentRecordID && !taskIsCancelled
    }
}
