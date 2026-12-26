// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CryptoKit
import Foundation

/// The SAK authorization of a document the client signed electronically (uznesenie
/// Predsedníctva SAK č. 20/6/2026, čl. 8 písm. b) and čl. 10 ods. 2): the clause the register
/// generates joins the client's ASiC-E as one more data object, and the advocate's signature
/// then covers the document and the clause together.
///
/// Every existing entry keeps its bytes; only `META-INF/manifest.xml` gains the clause, and only
/// when no signature covers the manifest. The engine signs the repacked container as an
/// existing one, at Baseline T, over all its data objects; `verifySigned` checks that before
/// the result is saved.
public enum AuthorizationContainer {
    public struct Clause: Equatable, Sendable {
        public let fileName: String
        public let data: Data

        /// SHA-256 as the register records it, in lowercase hex.
        public var sha256Hex: String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        public init(fileName: String, data: Data) throws {
            guard data.starts(with: Data("%PDF-".utf8)) else { throw Failure.clauseNotPDF }
            // NFC, because Finder hands out decomposed names and the ZIP name and the signature's
            // reference must be the same bytes.
            let name = ASiCEPackager.sanitizedFileName((fileName as NSString).lastPathComponent)
                .precomposedStringWithCanonicalMapping
            self.fileName = name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf"
            self.data = data
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case notAContainer
        case notASiCE
        case cadesContainer
        case unsigned
        case manifestSigned
        case malformedManifest
        case nameTaken(String)
        case clauseNotPDF
        case existingEntryChanged(String)
        case clauseChanged
        case signatureMissing
        case timestampMissing
        case timestampNotQualified
        case notCovered(String)

        public var errorDescription: String? {
            switch self {
            case .notAContainer:
                "Súbor nie je čitateľný kontajner ASiC-E."
            case .notASiCE:
                "Doložku možno pridať len do kontajnera ASiC-E."
            case .cadesContainer:
                "Kontajner s podpisom CAdES Chevron7 na autorizáciu nepodporuje. Použite kontajner s podpisom XAdES."
            case .unsigned:
                "Kontajner nemá žiadny podpis. Autorizuje sa dokument, ktorý klient podpísal."
            case .manifestSigned:
                "Podpis v kontajneri pokrýva aj zoznam súborov, preto by pridanie doložky tento podpis zrušilo."
            case .malformedManifest:
                "Zoznam súborov v kontajneri (META-INF/manifest.xml) sa nedá bezpečne doplniť."
            case let .nameTaken(name):
                "V kontajneri už je súbor „\(name)“. Premenujte doložku a pridajte ju znova."
            case .clauseNotPDF:
                "Doložka musí byť PDF, ktoré vygeneroval register autorizácií."
            case let .existingEntryChanged(name):
                "Podpísaný kontajner nezachoval súbor „\(name)“ bez zmeny. Výsledok sa neuložil."
            case .clauseChanged:
                "Podpísaný kontajner nezachoval doložku bez zmeny. Výsledok sa neuložil."
            case .signatureMissing:
                "V podpísanom kontajneri chýba nový podpis. Výsledok sa neuložil."
            case .timestampMissing:
                "Nový podpis nemá časovú pečiatku, ktorú autorizácia vyžaduje. Výsledok sa neuložil."
            case .timestampNotQualified:
                "Časová pečiatka nie je kvalifikovaná, autorizácia vyžaduje kvalifikovanú. Zvoľte v Nastaveniach kvalifikovanú autoritu. Výsledok sa neuložil."
            case let .notCovered(name):
                "Nový podpis nepokrýva súbor „\(name)“. Výsledok sa neuložil."
            }
        }
    }

    public typealias Entry = (name: String, data: Data)

    /// The container's documents: everything outside `META-INF/` except `mimetype`.
    public static func documents(in container: Data) throws -> [Entry] {
        guard let entries = ASiCEContainerVerifier.readEntries(container) else { throw Failure.notAContainer }
        return entries.filter(isDataObject)
    }

    /// The PDF the client signed, exactly as stored in the container: the register generates
    /// the clause for these bytes, never for a copy the signing portal started from.
    public static func signedPDFs(in container: Data) throws -> [Entry] {
        try documents(in: container).filter { $0.data.starts(with: Data("%PDF-".utf8)) }
    }

    /// The client's container with the clause added; every existing entry keeps its bytes.
    public static func adding(_ clause: Clause, to container: Data) throws -> Data {
        guard let entries = ASiCEContainerVerifier.readEntries(container) else { throw Failure.notAContainer }
        guard let mimetype = entries.first(where: { $0.name == "mimetype" }),
              String(decoding: mimetype.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                == ASiCEPackager.asicMimeType else {
            throw Failure.notASiCE
        }
        if entries.contains(where: { isCAdESEntry($0.name) }) { throw Failure.cadesContainer }
        let signatures = entries.filter { isXAdESSignature($0.name) }
        guard !signatures.isEmpty else { throw Failure.unsigned }
        for signature in signatures {
            let covered = ASiCEContainerVerifier.parseReferences(xml: String(decoding: signature.data, as: UTF8.self))
                .map { decodedURI($0.uri) }
            if covered.contains("META-INF/manifest.xml") { throw Failure.manifestSigned }
        }
        let documents = entries.filter(isDataObject)
        if documents.contains(where: { $0.name.lowercased() == clause.fileName.lowercased() }) {
            throw Failure.nameTaken(clause.fileName)
        }

        var files = entries.map { entry in
            ASiCEPackager.Entry(path: entry.name, data: entry.data, storeUncompressed: entry.name == "mimetype")
        }
        let manifestEntry = ASiCEPackager.Entry(path: "META-INF/manifest.xml", data: Data())
        if let index = files.firstIndex(where: { $0.path == manifestEntry.path }) {
            files[index].data = try manifest(files[index].data, adding: clause.fileName)
        } else {
            let listed = (documents.map(\.name) + [clause.fileName])
                .map { (path: $0, mediaType: ASiCEPackager.mediaType(forPath: $0)) }
            files.append(ASiCEPackager.Entry(path: manifestEntry.path,
                                             data: Data(ASiCEPackager.manifestXML(entries: listed).utf8)))
        }
        files.append(ASiCEPackager.Entry(path: clause.fileName, data: clause.data))
        return try ASiCEPackager().package(files: files)
    }

    /// Checks the advocate's signed container before it is saved: the client's entries and the
    /// clause are unchanged, and exactly one new signature covers every document and the clause.
    public static func verifySigned(_ signed: Data, from repacked: Data, clause: Clause) throws {
        guard let before = ASiCEContainerVerifier.readEntries(repacked),
              let after = ASiCEContainerVerifier.readEntries(signed) else { throw Failure.notAContainer }
        let afterByName = Dictionary(after.map { ($0.name, $0.data) }, uniquingKeysWith: { first, _ in first })
        for entry in before where entry.name != "META-INF/manifest.xml" {
            guard afterByName[entry.name] == entry.data else {
                throw entry.name == clause.fileName ? Failure.clauseChanged : Failure.existingEntryChanged(entry.name)
            }
        }
        let beforeNames = Set(before.map(\.name))
        let added = after.filter { isXAdESSignature($0.name) && !beforeNames.contains($0.name) }
        guard added.count == 1, let signature = added.first else { throw Failure.signatureMissing }
        let xml = String(decoding: signature.data, as: UTF8.self)
        // Structural: DSS names a timestamped signature Baseline B when it cannot trust the signer.
        guard xml.range(of: #"<([A-Za-z_][\w.-]*:)?SignatureTimeStamp[\s>]"#, options: .regularExpression) != nil else {
            throw Failure.timestampMissing
        }
        // A URI may appear with several digests. Match a complete pair from this signature.
        struct Reference: Hashable {
            let name: String
            let digest: String
        }
        let references = Set(ASiCEContainerVerifier.parseReferences(xml: xml).lazy.map {
            Reference(name: decodedURI($0.uri), digest: $0.digestBase64)
        })
        for document in before.filter(isDataObject) {
            let digest = Data(SHA256.hash(data: document.data)).base64EncodedString()
            guard references.contains(Reference(name: document.name, digest: digest)) else {
                throw Failure.notCovered(document.name)
            }
        }
    }

    // MARK: - Helpers

    private static func isDataObject(_ entry: Entry) -> Bool {
        entry.name != "mimetype" && !entry.name.hasPrefix("META-INF/") && !entry.name.hasSuffix("/")
    }

    private static func isXAdESSignature(_ name: String) -> Bool {
        name.hasPrefix("META-INF/") && name.lowercased().contains("signatures") && name.lowercased().hasSuffix(".xml")
    }

    private static func isCAdESEntry(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("meta-inf/asicmanifest") || (lower.hasPrefix("meta-inf/") && lower.hasSuffix(".p7s"))
    }

    /// DSS percent-encodes a space and keeps diacritics; other writers may encode both.
    private static func decodedURI(_ uri: String) -> String {
        uri.removingPercentEncoding ?? uri
    }

    /// Adds one `file-entry` before the closing tag, in the manifest's own namespace prefix.
    private static func manifest(_ data: Data, adding name: String) throws -> Data {
        let xml = String(decoding: data, as: UTF8.self)
        guard let close = xml.range(of: #"</([A-Za-z_][\w.-]*:)?manifest>"#, options: [.regularExpression, .backwards])
        else { throw Failure.malformedManifest }
        let tag = String(xml[close])
        let prefix = tag.dropFirst(2).dropLast("manifest>".count)
        let escaped = name.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let entry = "<\(prefix)file-entry \(prefix)full-path=\"\(escaped)\" \(prefix)media-type=\"application/pdf\"/>"
        var updated = xml
        updated.replaceSubrange(close, with: entry + tag)
        return Data(updated.utf8)
    }
}
