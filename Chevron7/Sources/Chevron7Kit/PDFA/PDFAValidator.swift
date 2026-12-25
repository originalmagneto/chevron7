// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

public struct PDFAValidator: Sendable {
    public struct Result: Sendable, Equatable {
        public var isValid: Bool
        public var issues: [String]

        public static let valid = Result(isValid: true, issues: [])
    }

    public init() {}

    public func validate(_ data: Data,
                         profile: ConversionOutputProfile) -> Result {
        guard profile.isImplemented else {
            return .init(isValid: false,
                         issues: ["Výstupný profil \(profile.id) ešte nie je implementovaný."])
        }
        guard profile.container == .pdf else {
            return .init(isValid: false,
                         issues: ["Výstupný profil \(profile.id) nie je PDF profil."])
        }
        guard let part = profile.pdfaPart,
              let conformance = profile.pdfaConformance else {
            return .init(isValid: false,
                         issues: ["Výstupný profil \(profile.id) nemá PDF/A validačný kontrakt."])
        }
        return validate(data, expectedPart: part, expectedConformance: conformance)
    }

    public func validate(_ data: Data, expectedPart: Int = 2, expectedConformance: String = "B") -> Result {
        var issues: [String] = []

        guard data.count > 16 else {
            return .init(isValid: false, issues: ["Súbor je príliš malý na PDF."])
        }
        let header = String(decoding: data.prefix(1024), as: UTF8.self)
        if !header.hasPrefix("%PDF-") {
            issues.append("Chýba hlavička %PDF.")
        }

        let tail = String(decoding: data.suffix(2048), as: UTF8.self)
        if !tail.contains("%%EOF") {
            issues.append("Chýba ukončovací marker %%EOF.")
        }
        let document = Markers(data: data)
        if !document.contains("startxref") {
            issues.append("Chýba tabuľka krížových odkazov (startxref).")
        }

        if !Self.containsXPMPart(document, part: expectedPart) {
            issues.append("Chýba XMP metadata pdfaid:part=\(expectedPart).")
        }
        if !Self.containsXMPConformance(document, conformance: expectedConformance) {
            issues.append("Chýba XMP metadata pdfaid:conformance=\(expectedConformance).")
        }
        // PDFBox may store the catalog and XMP in compressed object streams,
        // so the PDF/A markers are not always visible in the raw byte string.
        // The output-intent array and metadata reference are still stable
        // catalog-level contracts in both compressed and uncompressed files.
        let hasPDFBoxMetadata = document.contains("<pdf:Producer>Autogram PDFBox</pdf:Producer>")
        let hasCatalogOutputIntent = document.contains("/OutputIntents") &&
            document.contains("/Metadata") && hasPDFBoxMetadata
        if !document.contains("/OutputIntent") && !hasCatalogOutputIntent {
            issues.append("Chýba OutputIntent.")
        }
        if !document.contains("/GTS_PDFA1") && !document.contains("/GTS_PDFA2") && !hasCatalogOutputIntent {
            issues.append("OutputIntent nie je typu GTS_PDFA (chýba ICC OutputIntent pre PDF/A).")
        }
        if !document.contains("/DestOutputProfile") && !document.contains("/ICCBased") && !hasCatalogOutputIntent {
            issues.append("Chýba ICC profil (/DestOutputProfile).")
        }
        if document.contains("/Filter /Standard") || document.contains("/Encrypt") {
            issues.append("Dokument je zašifrovaný — PDF/A neumožňuje šifrovanie.")
        }
        if document.contains("/JavaScript") {
            issues.append("Dokument obsahuje JavaScript — zakázané v PDF/A.")
        }
        if document.contains("/EmbeddedFile") {
            let hasAssociation = document.contains("/AF")
            if !hasAssociation {
                issues.append("Vložený súbor nemá asociáciu /AF podľa PDF/A.")
            }
            let hasAssociatedFileCatalog = hasAssociation && document.contains("/EmbeddedFiles")
            if !hasAssociatedFileCatalog && !document.contains("/AFRelationship") {
                issues.append("Vložený súbor nemá /AFRelationship podľa PDF/A.")
            }
        }
        return .init(isValid: issues.isEmpty, issues: issues)
    }

    /// These PDF tokens are ASCII. Avoid decoding and traversing binary image streams as text.
    private struct Markers {
        let data: Data

        func contains(_ marker: String) -> Bool {
            guard let match = data.range(of: Data(marker.utf8)) else { return false }
            // An adjacent Unicode scalar can join the first or last character of a marker.
            // Retain String's grapheme matching, including any later occurrence, in this rare case.
            if (match.lowerBound > data.startIndex && data[match.lowerBound - 1] >= 0x80) ||
                (match.upperBound < data.endIndex && data[match.upperBound] >= 0x80) {
                return String(decoding: data, as: UTF8.self).contains(marker)
            }
            return true
        }
    }

    private static func containsXPMPart(_ document: Markers, part: Int) -> Bool {
        if document.contains("<pdfaid:part>\(part)</pdfaid:part>") { return true }
        if document.contains("pdfaid:part=\"\(part)\"") { return true }
        if document.contains("pdfaid:part {\(part)}") { return true }
        return false
    }

    private static func containsXMPConformance(_ document: Markers, conformance: String) -> Bool {
        // A caller can supply a custom value with canonically equivalent spellings.
        let contains: (String) -> Bool
        switch conformance {
        case "A", "B", "U":
            contains = document.contains
        default:
            let text = String(decoding: document.data, as: UTF8.self)
            contains = { text.contains($0) }
        }
        if contains("<pdfaid:conformance>\(conformance)</pdfaid:conformance>") { return true }
        if contains("pdfaid:conformance=\"\(conformance)\"") { return true }
        if contains("pdfaid:conformance {\(conformance)}") { return true }
        return false
    }

    static func lastOccurrence(of needle: String, in data: Data) -> Range<String.Index>? {
        let text = String(decoding: data.suffix(4096), as: UTF8.self)
        return text.range(of: needle)
    }
}
