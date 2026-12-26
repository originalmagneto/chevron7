// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// Decodes the engine's inspection or validation payload (machine protocol v1 INSPECT,
/// v2 VALIDATE) into a `SignatureTree`. Both share one shape; only the states differ.
final class SignatureTreeDecoder {
    // Each revision can repeat every earlier timestamp. Share parsed dates only within this tree.
    private lazy var formatter = ISO8601DateFormatter()
    private var dates: [String: Date?] = [:]

    private init() {}

    static func tree(from payload: [String: JSONValue]) -> SignatureTree {
        SignatureTreeDecoder().decode(payload)
    }

    private func decode(_ payload: [String: JSONValue]) -> SignatureTree {
        SignatureTree(
            signatures: array(payload["signatures"]).compactMap(signature(from:)),
            documents: array(payload["documents"]).compactMap(dataObject(from:)))
    }

    private func signature(from value: JSONValue) -> DocumentSignatureInfo? {
        guard case .object(let object) = value, let id = string(object["id"]) else { return nil }
        let indication = string(object["indication"])
        let state: DocumentSignatureInfo.State
        if indication?.uppercased().contains("INDETERMINATE") == true {
            state = .indeterminate
        } else if bool(object["valid"]) == true {
            state = .valid
        } else {
            state = .invalid
        }
        let intact = array(object["timestamps"]).compactMap { timestamp -> [String: JSONValue]? in
            guard case .object(let fields) = timestamp,
                  bool(fields["cryptographicIntegrity"]) == true || bool(fields["valid"]) == true else { return nil }
            return fields
        }
        // A timestamp inside the signed data dates the data, never the signature; an engine
        // payload without `inSignedData` lists signature timestamps only.
        let firstIntact = intact.first { bool($0["inSignedData"]) != true }
        // The engine lists every document timestamp of an earlier revision the signature
        // covers, oldest first; the signature's own is the latest of them (F15).
        let firstData = intact.filter { bool($0["inSignedData"]) == true }.max { lhs, rhs in
            let left = date(lhs["productionTime"]) ?? .distantPast
            let right = date(rhs["productionTime"]) ?? .distantPast
            return left < right
        }
        let intactTimestamp = firstIntact != nil
        return DocumentSignatureInfo(
            id: id,
            signerDisplayName: string(object["signerDisplayName"]) ?? "Neznámy podpisovateľ",
            format: string(object["format"]),
            signingTime: date(object["signingTime"]),
            hasQualifiedTimestamp: bool(object["qualifiedTimestampValid"]) == true,
            hasTimestamp: intactTimestamp,
            state: state,
            detail: string(object["validationReason"]) ?? string(object["subIndication"]),
            coveredDocuments: array(object["documents"]).compactMap(string),
            certificateQualification: string(object["signerCertificateQualification"]),
            timestampAuthority: firstIntact.flatMap { string($0["producer"]) },
            timestampTime: firstIntact.flatMap { date($0["productionTime"]) },
            dataTimestamp: firstData.map { fields in
                DocumentSignatureInfo.DataTimestamp(
                    authority: string(fields["producer"]),
                    time: date(fields["productionTime"]),
                    isQualified: string(fields["qualification"]) == "QTSA" && bool(fields["valid"]) == true)
            },
            subIndication: string(object["subIndication"]))
    }

    private func dataObject(from value: JSONValue) -> SignedDataObject? {
        guard case .object(let object) = value, let name = string(object["name"]) else { return nil }
        if case .object(let nested)? = object["nested"] {
            let kind = SignedDataObject.Kind(rawValue: string(nested["kind"]) ?? "") ?? .pdf
            return SignedDataObject(name: name, content: .signed(kind, decode(nested)))
        }
        if let skipped = string(object["nestedSkipped"]) {
            if let reason = SignedDataObject.SkipReason(rawValue: skipped) {
                return SignedDataObject(name: name, content: .skipped(reason))
            }
            // A future skip reason stays visible as an unverified data object.
            return SignedDataObject(name: name, content: .failed)
        }
        if string(object["nestedError"]) != nil {
            return SignedDataObject(name: name, content: .failed)
        }
        return SignedDataObject(name: name, content: .plain)
    }

    private func date(_ value: JSONValue?) -> Date? {
        guard let text = string(value) else { return nil }
        if let cached = dates[text] { return cached }
        let parsed = formatter.date(from: text)
        // Keep failed parses too. Assigning nil through the subscript would remove the key.
        dates.updateValue(parsed, forKey: text)
        return parsed
    }

    private func array(_ value: JSONValue?) -> [JSONValue] {
        guard case .array(let values)? = value else { return [] }
        return values
    }

    private func string(_ value: JSONValue?) -> String? {
        guard case .string(let text)? = value else { return nil }
        return text
    }

    private func bool(_ value: JSONValue?) -> Bool? {
        guard case .bool(let flag)? = value else { return nil }
        return flag
    }
}
