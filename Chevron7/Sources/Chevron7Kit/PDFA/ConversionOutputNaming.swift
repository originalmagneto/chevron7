// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// Keeps ZaKo output files next to the source document and makes every
/// generated artifact traceable to that source.
public enum ConversionOutputNaming {
    /// The document name a person reads, from a file name: a name saved from the web often
    /// keeps its URL encoding ("z%cc%8ca%cc%81dost" for "žádost"), and macOS may hand it
    /// over decomposed. Anything that does not decode stays as it was.
    public static func readableName(_ fileName: String) -> String {
        var name = fileName
        if name.contains("%"), let decoded = name.removingPercentEncoding, !decoded.isEmpty {
            name = decoded
        }
        return name.precomposedStringWithCanonicalMapping
    }

    public static func pdfFileName(originalDocumentName: String,
                                   requestedDocumentName: String) -> String {
        let original = documentStem(originalDocumentName, fallback: "dokument")
        let requested = documentStem(requestedDocumentName, fallback: "")

        guard !requested.isEmpty else {
            return "\(original)-konvertovane.pdf"
        }

        if requested.caseInsensitiveCompare(original) == .orderedSame {
            return "\(original)-konvertovane.pdf"
        }
        if requested.range(of: original, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            return "\(requested)-konvertovane.pdf"
        }
        return "\(original)-\(requested).pdf"
    }

    public static func xdcfFileName(originalDocumentName: String,
                                    pdfFileName: String,
                                    evidenceNumber: String?) -> String {
        let original = documentStem(originalDocumentName, fallback: "dokument")
        let pdfStem = documentStem(pdfFileName, fallback: original)
        let evidence = evidenceNumber.map(ASiCEPackager.sanitizedFileName) ?? ""
        if evidence.isEmpty {
            return "\(pdfStem)-dolozka.xml.xdcf"
        }
        return "\(pdfStem)-\(evidence).xml.xdcf"
    }

    /// The PDF/A's name inside the client ASiC-E, which the clause and the record carry as
    /// NewDocumentName: the advocate's "Názov výstupu (PDF/A)", sanitized, with ".pdf" ensured
    /// (as in the podpisuj.sk reference, the two are one value). `fallback` is used when the
    /// requested name sanitizes to nothing.
    public static func containerDocumentName(newDocumentName: String, fallback: String) -> String {
        var name = ASiCEPackager.sanitizedFileName(newDocumentName)
        if name.isEmpty { name = ASiCEPackager.sanitizedFileName(fallback) }
        if name.isEmpty { name = "dokument" }
        return (name as NSString).pathExtension.lowercased() == "pdf" ? name : "\(name).pdf"
    }

    /// The clause's name inside the client ASiC-E: "<evidence number>.xml.xdcf", as in the
    /// podpisuj.sk reference, or "dolozka.xml.xdcf" without a usable number.
    public static func containerClauseName(evidenceNumber: String?) -> String {
        let evidence = evidenceNumber.map(ASiCEPackager.sanitizedFileName) ?? ""
        return "\(evidence.isEmpty ? "dolozka" : evidence).xml.xdcf"
    }

    public static func asicFileName(pdfFileName: String) -> String {
        "\(documentStem(pdfFileName, fallback: "konverzia")).asice"
    }

    public static func deliveryPDFFileName(in directory: URL,
                                           preferredName: String,
                                           fileManager: FileManager = .default) -> String {
        uniqueURL(in: directory, fileName: preferredName, fileManager: fileManager).lastPathComponent
    }

    public static func outputDirectory(sourceURL: URL?,
                                       fallback: URL,
                                       fileManager: FileManager = .default) -> URL {
        if let sourceURL {
            let directory = sourceURL.standardizedFileURL.deletingLastPathComponent()
            if fileManager.isWritableFile(atPath: directory.path) {
                return directory
            }
        }
        return fallback
    }

    public static func outputDirectory(sourceURL: URL?,
                                       preferredDirectory: URL?,
                                       fallback: URL,
                                       fileManager: FileManager = .default) -> URL {
        if let preferredDirectory,
           fileManager.isWritableFile(atPath: preferredDirectory.path) {
            return preferredDirectory
        }
        return outputDirectory(sourceURL: sourceURL, fallback: fallback, fileManager: fileManager)
    }

    /// Whether the delivered file went to the app's own output folder because the
    /// original's folder took no writes (an attachment opened from Mail lives in
    /// Mail's own container), not because the advocate chose another folder.
    public static func deliveredToFallback(outputDirectory: URL, fallback: URL, sourceURL: URL?) -> Bool {
        func path(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        guard path(outputDirectory) == path(fallback) else { return false }
        guard let sourceURL else { return true }
        return path(sourceURL.deletingLastPathComponent()) != path(fallback)
    }

    /// Said on the done screen and in the Register for a row `deliveredToFallback`.
    public static func fallbackNotice(folderName: String) -> String {
        "Výstup sa uložil do priečinka „\(folderName)“, lebo do priečinka originálu sa nedá zapisovať "
            + "(napríklad príloha otvorená z Mailu). Kópiu uložíte cez „Uložiť ako…“."
    }

    public static func uniqueURL(in directory: URL,
                                 fileName: String,
                                 fileManager: FileManager = .default) -> URL {
        let base = documentStem(fileName, fallback: "konverzia")
        let ext = (fileName as NSString).pathExtension
        var index = 1
        while true {
            let suffix = index == 1 ? "" : " (\(index))"
            let candidate = directory.appendingPathComponent("\(base)\(suffix)")
                .appendingPathExtension(ext.isEmpty ? "pdf" : ext)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    private static func documentStem(_ name: String, fallback: String) -> String {
        var sanitized = ASiCEPackager.sanitizedFileName(name)
        if sanitized.isEmpty {
            sanitized = fallback
        }
        let pathExtension = (sanitized as NSString).pathExtension
        if !pathExtension.isEmpty {
            sanitized = (sanitized as NSString).deletingPathExtension
        }
        return sanitized.isEmpty ? fallback : sanitized
    }
}