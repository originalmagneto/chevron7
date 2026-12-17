// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Security

/// What a CMS signature (a PAdES `/Contents`, a CAdES `.p7s`, an RFC 3161 token) says about
/// itself, read from its DER structure alone. Nothing here checks a digest, a signature value,
/// a certificate chain or revocation: it is what Quick Look may show, never a validation.
/// Any structure it does not recognise gives nil or an empty field instead of a guess.
public struct CMSSignatureSummary: Sendable, Equatable {
    /// The certificate the signer info names, or the first one when none matches.
    public var signerCertificate: Data?
    /// The `signingTime` signed attribute, as claimed by the signer.
    public var claimedSigningTime: Date?
    /// The signature timestamp (unsigned attribute `id-aa-signatureTimeStampToken`).
    public var timestamp: Timestamp?
    /// `certificate-values` or `revocation-values` are embedded (CAdES LT material).
    public var hasValidationData: Bool
    /// An archive timestamp is embedded (CAdES LTA).
    public var hasArchiveTimestamp: Bool

    public struct Timestamp: Sendable, Equatable {
        /// `genTime` of the token's TSTInfo, as the authority claims it.
        public var time: Date?
        /// The subject summary of the token's signing certificate, unchecked.
        public var authority: String?
    }

    static let signedDataOID = "1.2.840.113549.1.7.2"
    static let signingTimeOID = "1.2.840.113549.1.9.5"
    static let signatureTimestampOID = "1.2.840.113549.1.9.16.2.14"
    static let certificateValuesOID = "1.2.840.113549.1.9.16.2.23"
    static let revocationValuesOID = "1.2.840.113549.1.9.16.2.24"
    static let archiveTimestampV3OID = "0.4.0.1733.2.4"
    static let archiveTimestampOIDs: Set<String> = [archiveTimestampV3OID, "1.2.840.113549.1.9.16.2.27", "1.2.840.113549.1.9.16.2.48"]

    /// Reads a DER `ContentInfo` holding `SignedData`. Trailing bytes (the zero padding of a
    /// PDF `/Contents`) are ignored.
    public init?(der data: Data) {
        let bytes = [UInt8](data)
        guard let parts = Self.signedData(bytes: bytes) else { return nil }
        let signerInfo = parts.signerInfos.first
        signerCertificate = Self.signerCertificate(bytes: bytes, certificates: parts.certificates, signerInfo: signerInfo)
        claimedSigningTime = nil
        timestamp = nil
        hasValidationData = false
        hasArchiveTimestamp = false
        guard let signerInfo else { return }
        for child in DERNode.children(bytes: bytes, in: signerInfo.contentRange) {
            switch child.tag {
            case 0xA0:
                for (oid, value) in Self.attributes(bytes: bytes, in: child) where oid == Self.signingTimeOID {
                    claimedSigningTime = value.flatMap { Self.time(bytes: bytes, node: $0) }
                }
            case 0xA1:
                for (oid, value) in Self.attributes(bytes: bytes, in: child) {
                    if oid == Self.signatureTimestampOID, timestamp == nil, let value {
                        timestamp = Self.timestampToken(Data(bytes[value.fullRange]))
                            ?? Timestamp(time: nil, authority: nil)
                    } else if oid == Self.certificateValuesOID || oid == Self.revocationValuesOID {
                        hasValidationData = true
                    } else if Self.archiveTimestampOIDs.contains(oid) {
                        hasArchiveTimestamp = true
                    }
                }
            default:
                break
            }
        }
    }

    /// The time and authority of an RFC 3161 timestamp token (a `ContentInfo` with a TSTInfo).
    public static func timestampToken(_ data: Data) -> Timestamp? {
        let bytes = [UInt8](data)
        guard let parts = signedData(bytes: bytes) else { return nil }
        var time: Date?
        let encapsulated = DERNode.children(bytes: bytes, in: parts.encapsulatedContent.contentRange)
        if encapsulated.count >= 2, encapsulated[1].tag == 0xA0,
           let octets = DERNode.children(bytes: bytes, in: encapsulated[1].contentRange).first, octets.tag == 0x04,
           let info = DERNode.firstTLV(bytes: bytes, at: octets.contentRange.lowerBound), info.tag == 0x30 {
            time = DERNode.children(bytes: bytes, in: info.contentRange)
                .first { $0.tag == 0x18 }
                .flatMap { Self.time(bytes: bytes, node: $0) }
        }
        let certificate = signerCertificate(bytes: bytes, certificates: parts.certificates,
                                            signerInfo: parts.signerInfos.first)
        return Timestamp(time: time, authority: certificate.flatMap(CertificateNames.subjectSummary))
    }

    // MARK: - DER walking

    private struct SignedDataParts {
        var encapsulatedContent: DERNode
        var certificates: [DERNode]
        var signerInfos: [DERNode]
    }

    private static func signedData(bytes: [UInt8]) -> SignedDataParts? {
        guard let contentInfo = DERNode.firstTLV(bytes: bytes, at: 0), contentInfo.tag == 0x30 else { return nil }
        let info = DERNode.children(bytes: bytes, in: contentInfo.contentRange)
        guard info.count >= 2, info[0].tag == 0x06, info[0].oidString(bytes: bytes) == signedDataOID,
              info[1].tag == 0xA0,
              let signed = DERNode.children(bytes: bytes, in: info[1].contentRange).first, signed.tag == 0x30
        else { return nil }
        let fields = DERNode.children(bytes: bytes, in: signed.contentRange)
        // version, digestAlgorithms, encapContentInfo, [0] certificates?, [1] crls?, signerInfos
        guard fields.count >= 4, fields[2].tag == 0x30, let signerInfos = fields.last, signerInfos.tag == 0x31
        else { return nil }
        let certificates = fields.first { $0.tag == 0xA0 }
            .map { DERNode.children(bytes: bytes, in: $0.contentRange).filter { $0.tag == 0x30 } } ?? []
        return SignedDataParts(encapsulatedContent: fields[2], certificates: certificates,
                               signerInfos: DERNode.children(bytes: bytes, in: signerInfos.contentRange)
                                   .filter { $0.tag == 0x30 })
    }

    private static func signerCertificate(bytes: [UInt8], certificates: [DERNode], signerInfo: DERNode?) -> Data? {
        let candidates = certificates.map { Data(bytes[$0.fullRange]) }
        guard let signerInfo else { return candidates.first }
        let fields = DERNode.children(bytes: bytes, in: signerInfo.contentRange)
        // sid: issuerAndSerialNumber is a SEQUENCE { issuer Name, serialNumber INTEGER }.
        if fields.count >= 2, fields[1].tag == 0x30 {
            let sid = DERNode.children(bytes: bytes, in: fields[1].contentRange)
            if sid.count >= 2, sid[1].tag == 0x02 {
                let issuer = Data(bytes[sid[0].fullRange])
                let serial = Self.trimmed(Array(bytes[sid[1].contentRange]))
                if let match = candidates.first(where: { certificate in
                    guard let named = X509Inspector.issuerAndSerial(certificateData: certificate) else { return false }
                    return named.issuerDER == issuer && Self.trimmed(named.serialRaw) == serial
                }) {
                    return match
                }
            }
        }
        return candidates.first
    }

    private static func trimmed(_ serial: [UInt8]) -> [UInt8] {
        Array(serial.drop { $0 == 0 })
    }

    /// The attributes of a `[0]` or `[1]` attribute set: their OIDs and first values.
    private static func attributes(bytes: [UInt8], in set: DERNode) -> [(String, DERNode?)] {
        DERNode.children(bytes: bytes, in: set.contentRange).compactMap { attribute in
            guard attribute.tag == 0x30 else { return nil }
            let pair = DERNode.children(bytes: bytes, in: attribute.contentRange)
            guard pair.count >= 2, pair[0].tag == 0x06, pair[1].tag == 0x31 else { return nil }
            return (pair[0].oidString(bytes: bytes), DERNode.children(bytes: bytes, in: pair[1].contentRange).first)
        }
    }

    private static func time(bytes: [UInt8], node: DERNode) -> Date? {
        guard node.tag == 0x17 || node.tag == 0x18, node.contentRange.count <= 32 else { return nil }
        var text = String(decoding: bytes[node.contentRange], as: UTF8.self)
        // Fractions of a second ("…45.123Z") are dropped; the preview shows minutes.
        if let dot = text.firstIndex(of: "."), text.hasSuffix("Z") {
            text = String(text[..<dot]) + "Z"
        }
        return RFC3161TimestampClient.parseTimestamp(text, isGeneralized: node.tag == 0x18)
    }
}

/// Subject and issuer names of a certificate, for display only.
public enum CertificateNames {
    /// The subject summary macOS gives (usually the common name), unchecked.
    public static func subjectSummary(_ certificate: Data) -> String? {
        SecCertificateCreateWithData(nil, certificate as CFData)
            .flatMap { SecCertificateCopySubjectSummary($0) as String? }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The common name of the subject's organisation, when the certificate names one.
    public static func subjectOrganization(_ certificate: Data) -> String? {
        X509Inspector.facts(certificateData: certificate)
            .flatMap { attributes($0.subjectRFC2253)["O"] }
    }

    /// "CN, O" of the issuer, or whichever of the two it has.
    public static func issuer(_ certificate: Data) -> String? {
        guard let facts = X509Inspector.facts(certificateData: certificate) else { return nil }
        let names = attributes(facts.issuerRFC2253)
        let parts = [names["CN"], names["O"]].compactMap { $0 }
        var unique: [String] = []
        for part in parts where !unique.contains(part) { unique.append(part) }
        return unique.isEmpty ? nil : unique.joined(separator: ", ")
    }

    /// The first value of each attribute of an RFC 2253 name, unescaped.
    static func attributes(_ rfc2253: String) -> [String: String] {
        var result: [String: String] = [:]
        var current = ""
        var escaped = false
        var parts: [String] = []
        for character in rfc2253 {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "," || character == "+" {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current)
        for part in parts {
            guard let equals = part.firstIndex(of: "=") else { continue }
            let key = String(part[..<equals]).trimmingCharacters(in: .whitespaces)
            let value = String(part[part.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            if result[key] == nil, !value.isEmpty, !value.hasPrefix("#") { result[key] = value }
        }
        return result
    }
}

