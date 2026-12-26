// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import PDFKit

/// What Finder's Quick Look shows for a signed file: an ASiC-E container or a PDF. A summary of
/// the files and of what each signature says about itself, then the pages of the PDFs.
///
/// Read from the file's structure alone: nothing here checks a certificate, a digest or a
/// timestamp, and the summary says so, because an extension cannot reach the trust lists and a
/// preview must never look like a validation.
public struct ContainerPreview: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case container
        case pdf
    }

    public struct File: Sendable, Equatable {
        public let name: String
        public let size: Int
        /// Pages of a PDF that PDFKit opens; nil for other files.
        public var pageCount: Int? = nil
        /// PAdES signatures inside a PDF.
        public var embeddedSignatureCount: Int = 0

        public init(name: String, size: Int, pageCount: Int? = nil, embeddedSignatureCount: Int = 0) {
            self.name = name
            self.size = size
            self.pageCount = pageCount
            self.embeddedSignatureCount = embeddedSignatureCount
        }
    }

    public struct Signature: Sendable, Equatable {
        public enum Format: String, Sendable, Equatable {
            case xades = "XAdES"
            case cades = "CAdES"
            case pades = "PAdES"
            case pkcs7 = "PDF PKCS#7"
        }

        /// The subject summary of the signing certificate, as written there, unchecked.
        public var signer: String?
        public var organization: String?
        /// "CN, O" of the certificate's issuer, unchecked.
        public var issuer: String?
        /// The name carries a mandate ("OPRÁVNENIE …", "mandát"), as `MandateCertificate` reads it.
        public var isMandate: Bool = false
        /// The signing time the signature claims for itself.
        public var claimedSigningTime: Date?
        public var format: Format?
        /// The baseline level the structure suggests ("B", "T", "LT", "LTA").
        public var level: String?
        public var timestamp: CMSSignatureSummary.Timestamp?
        /// Documents the signature references, by name.
        public var covers: [String] = []
        /// For a PDF signature inside a container: the file that carries it.
        public var embeddedIn: String?

        public var hasSignatureTimestamp: Bool { timestamp != nil }
    }

    public let kind: Kind
    public let files: [File]
    public let signatures: [Signature]
    /// PDF document timestamps (PAdES), with the file that carries them.
    public let documentTimestamps: [(file: String, timestamp: CMSSignatureSummary.Timestamp)]
    /// Signatures found but not read (a `.p7s` whose structure is unknown), so the preview
    /// never calls a signed container unsigned.
    public let unreadableSignatureCount: Int
    public let pdfs: [(name: String, data: Data)]

    public static func == (lhs: ContainerPreview, rhs: ContainerPreview) -> Bool {
        lhs.kind == rhs.kind && lhs.files == rhs.files && lhs.signatures == rhs.signatures
            && lhs.documentTimestamps.map(\.file) == rhs.documentTimestamps.map(\.file)
            && lhs.documentTimestamps.map(\.timestamp) == rhs.documentTimestamps.map(\.timestamp)
            && lhs.unreadableSignatureCount == rhs.unreadableSignatureCount
            && lhs.pdfs.map(\.name) == rhs.pdfs.map(\.name) && lhs.pdfs.map(\.data) == rhs.pdfs.map(\.data)
    }

    /// All signatures, the unread ones included.
    public var signatureCount: Int { signatures.count + unreadableSignatureCount }

    // MARK: - Reading

    public init?(container: Data) {
        guard let entries = ASiCEContainerVerifier.readEntries(container),
              entries.contains(where: { $0.name == "mimetype" || $0.name.hasPrefix("META-INF/") }) else { return nil }
        kind = .container
        let documents = entries.filter { $0.name != "mimetype" && !$0.name.hasPrefix("META-INF/") && !$0.name.hasSuffix("/") }
        pdfs = documents.filter { $0.data.starts(with: Data("%PDF-".utf8)) }.map { ($0.name, $0.data) }

        var signatures = entries
            .filter { $0.name.hasPrefix("META-INF/") && $0.name.lowercased().contains("signatures")
                && $0.name.lowercased().hasSuffix(".xml") }
            .sorted { $0.name < $1.name }
            .flatMap { Self.xadesSignatures(xml: $0.data) }

        var cadesIndices: [String: [Int]] = [:]
        var unreadable = 0
        for entry in entries.sorted(by: { $0.name < $1.name })
        where entry.name.hasPrefix("META-INF/") && entry.name.lowercased().hasSuffix(".p7s") {
            guard let cms = CMSSignatureSummary(der: entry.data) else {
                unreadable += 1
                continue
            }
            var signature = Self.signature(cms: cms, format: .cades)
            signature.level = Self.cadesLevel(cms)
            cadesIndices[entry.name, default: []].append(signatures.count)
            signatures.append(signature)
        }
        // Read each manifest once, in archive order, and only if a CAdES signature was readable.
        if !cadesIndices.isEmpty {
            for entry in entries where entry.name.hasPrefix("META-INF/") && entry.name.lowercased().contains("asicmanifest") {
                Self.applyManifest(entry.data, indices: cadesIndices, to: &signatures)
            }
        }

        var files: [File] = []
        var timestamps: [(String, CMSSignatureSummary.Timestamp)] = []
        for document in documents {
            var file = File(name: document.name, size: document.data.count)
            if document.data.starts(with: Data("%PDF-".utf8)) {
                let scan = Self.pdfScan(document.data)
                file.pageCount = PDFDocument(data: document.data)?.pageCount
                file.embeddedSignatureCount = scan.signatures.count
                signatures += Self.padesSignatures(scan, file: document.name, embedded: true)
                timestamps += scan.documentTimestamps.map { (document.name, $0.documentTimestamp ?? .init(time: nil, authority: nil)) }
            }
            files.append(file)
        }
        self.files = files
        self.signatures = signatures
        documentTimestamps = timestamps
        unreadableSignatureCount = unreadable
    }

    /// A PDF, signed or not. Nil when the bytes are not a PDF.
    public init?(pdf data: Data, name: String) {
        guard data.starts(with: Data("%PDF-".utf8)) else { return nil }
        kind = .pdf
        let scan = Self.pdfScan(data)
        files = [File(name: name, size: data.count, pageCount: PDFDocument(data: data)?.pageCount,
                      embeddedSignatureCount: scan.signatures.count)]
        signatures = Self.padesSignatures(scan, file: name, embedded: false)
        documentTimestamps = scan.documentTimestamps.map { (name, $0.documentTimestamp ?? .init(time: nil, authority: nil)) }
        unreadableSignatureCount = 0
        pdfs = [(name, data)]
    }

    /// The most pages of the inner PDFs a preview shows; Quick Look must answer quickly,
    /// and a scanned file can have hundreds.
    public static let maximumPreviewPages = 30

    // MARK: - Rendering

    /// The summary pages followed by the pages of the PDFs, at most `maximumPreviewPages`;
    /// the summary says when pages were left out.
    public func renderedPDF(containerName: String) -> Data {
        let documents = pdfs.compactMap { PDFDocument(data: $0.data) }.filter { !$0.isLocked }
        let total = documents.reduce(0) { $0 + $1.pageCount }
        let shown = min(total, Self.maximumPreviewPages)
        let summary = PreviewSummaryRenderer.render(summary(name: containerName, pages: (shown: shown, total: total)))
        let output = PDFDocument(data: summary) ?? PDFDocument()
        var remaining = shown
        for document in documents where remaining > 0 {
            for index in 0..<min(document.pageCount, remaining) {
                if let page = document.page(at: index) {
                    output.insert(page, at: output.pageCount)
                }
            }
            remaining -= min(document.pageCount, remaining)
        }
        return output.dataRepresentation() ?? summary
    }

    /// The text of the summary, line by line, as the pages show it; kept apart from drawing so
    /// it can be tested.
    public func summaryLines(containerName: String, pages: (shown: Int, total: Int)? = nil) -> [String] {
        summary(name: containerName, pages: pages).lines
    }

    /// The summary as blocks for the renderer.
    public func summary(name: String, pages: (shown: Int, total: Int)? = nil) -> PreviewSummary {
        var blocks: [PreviewSummary.Block] = []
        let signed = signatureCount > 0 || !documentTimestamps.isEmpty
        let formats = Self.unique(signatures.compactMap { $0.embeddedIn == nil || kind == .pdf ? $0.format?.rawValue : nil })
        let pageTotal = files.compactMap(\.pageCount).reduce(0, +)

        var subtitle: [String]
        switch kind {
        case .container:
            let ownSignatures = signatures.filter { $0.embeddedIn == nil }.count + unreadableSignatureCount
            subtitle = [ownSignatures > 0 ? "Podpísaný kontajner" : signatureCount > 0 ? "Kontajner bez vlastného podpisu" : "Kontajner bez podpisu",
                        Self.count(files.count, "súbor", "súbory", "súborov")]
        case .pdf:
            subtitle = [signatures.isEmpty ? (documentTimestamps.isEmpty ? "PDF bez podpisu" : "PDF s časovou pečiatkou")
                            : "Podpísané PDF"]
            if pageTotal > 0 { subtitle.append(Self.count(pageTotal, "strana", "strany", "strán")) }
        }
        if signatureCount > 0 { subtitle.append(Self.count(signatureCount, "podpis", "podpisy", "podpisov")) }
        if !documentTimestamps.isEmpty {
            subtitle.append(Self.count(documentTimestamps.count, "časová pečiatka", "časové pečiatky", "časových pečiatok"))
        }
        blocks.append(.header(PreviewSummary.Header(
            badges: [kind == .container ? "ASiC-E" : "PDF"] + formats,
            title: name,
            subtitle: subtitle.joined(separator: " · "),
            symbol: signed ? "signature" : "doc.text",
            showsUnverified: signed)))

        if signed {
            blocks.append(.notice(title: "Neoverené",
                                  body: "Údaje sú prečítané zo súboru bez overenia certifikátov, časových pečiatok a zmien dokumentu. Podpisy overíte otvorením súboru v Chevron7."))
        } else {
            blocks.append(.notice(title: "Bez podpisu",
                                  body: kind == .pdf ? "V tomto PDF sa nenašiel elektronický podpis ani časová pečiatka."
                                      : "Kontajner neobsahuje podpis ani časovú pečiatku."))
        }

        if signatureCount > 0 {
            blocks.append(.section(title: "Podpisy", count: signatureCount))
            for signature in signatures.prefix(Self.maximumCards) {
                blocks.append(.card(card(for: signature)))
            }
            if signatures.count > Self.maximumCards {
                blocks.append(.note("A ďalšie podpisy (\(signatures.count - Self.maximumCards)), ukáže ich Chevron7."))
            }
            if unreadableSignatureCount > 0 {
                blocks.append(.note("\(Self.count(unreadableSignatureCount, "ďalší podpis", "ďalšie podpisy", "ďalších podpisov")) CAdES, podrobnosti ukáže Chevron7."))
            }
        }

        if !documentTimestamps.isEmpty {
            blocks.append(.section(title: "Časové pečiatky dokumentu", count: documentTimestamps.count))
            for (file, timestamp) in documentTimestamps.prefix(Self.maximumCards) {
                var rows: [(String, String)] = []
                rows.append(("Čas", timestamp.time.map { Self.dateFormatter.string(from: $0) } ?? "neprečítaný"))
                if kind == .container { rows.append(("Súbor", file)) }
                blocks.append(.card(PreviewSummary.Card(
                    symbol: "clock", initials: nil,
                    title: timestamp.authority ?? "Časová pečiatka dokumentu",
                    subtitle: "Časová pečiatka dokumentu PDF",
                    chips: [], rows: rows.map { PreviewSummary.Row(label: $0.0, value: $0.1) })))
            }
        }

        blocks.append(.section(title: kind == .container ? "Obsah kontajnera" : "Dokument", count: kind == .container ? files.count : nil))
        for file in files.prefix(Self.maximumFiles) {
            blocks.append(.file(PreviewSummary.FileRow(name: file.name, detail: fileDetail(file),
                                                      pathExtension: (file.name as NSString).pathExtension)))
        }
        if files.count > Self.maximumFiles {
            blocks.append(.note("A ďalšie súbory (\(files.count - Self.maximumFiles)), ukáže ich Chevron7."))
        }

        if let pages, pages.shown < pages.total {
            blocks.append(.note("Náhľad ukazuje prvých \(pages.shown) strán z \(pages.total)."))
        }
        let footer: String
        if pages.map({ $0.shown > 0 }) ?? !pdfs.isEmpty {
            footer = "Ďalej nasledujú strany dokumentu."
        } else {
            footer = "Obsah súborov ukáže Chevron7."
        }
        blocks.append(.footer(footer))
        return PreviewSummary(blocks: blocks)
    }

    static let maximumCards = 20
    static let maximumFiles = 40

    private func card(for signature: Signature) -> PreviewSummary.Card {
        var chips: [String] = []
        if let format = signature.format {
            chips.append([format.rawValue, signature.level.map { "BASELINE \($0)" }].compactMap { $0 }.joined(separator: " "))
        }
        if signature.isMandate { chips.append("Mandátny certifikát") }
        if signature.hasSignatureTimestamp { chips.append("Časová pečiatka") }

        var rows: [PreviewSummary.Row] = []
        if let time = signature.claimedSigningTime {
            rows.append(.init(label: "Čas podpisu", value: "\(Self.dateFormatter.string(from: time)), údaj z podpisu"))
        }
        if let timestamp = signature.timestamp {
            let value = [timestamp.time.map { Self.dateFormatter.string(from: $0) }, timestamp.authority]
                .compactMap { $0 }.joined(separator: " · ")
            rows.append(.init(label: "Časová pečiatka", value: value.isEmpty ? "áno, údaje neprečítané" : value))
        } else {
            rows.append(.init(label: "Časová pečiatka", value: "bez časovej pečiatky"))
        }
        if let issuer = signature.issuer { rows.append(.init(label: "Vydavateľ", value: issuer)) }
        if let file = signature.embeddedIn, kind == .container {
            rows.append(.init(label: "Umiestnenie", value: "podpis vnútri súboru \(file)"))
        } else if !signature.covers.isEmpty, kind == .container {
            rows.append(.init(label: "Pokrýva", value: signature.covers.joined(separator: ", ")))
        }
        return PreviewSummary.Card(symbol: nil, initials: Self.initials(signature.signer),
                                   title: signature.signer ?? "Podpisujúci neuvedený",
                                   subtitle: signature.organization, chips: chips, rows: rows)
    }

    private func fileDetail(_ file: File) -> String {
        var parts: [String] = []
        let ext = (file.name as NSString).pathExtension.uppercased()
        if !ext.isEmpty { parts.append(ext) }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
        if let pages = file.pageCount { parts.append(Self.count(pages, "strana", "strany", "strán")) }
        if file.embeddedSignatureCount > 0, kind == .container {
            parts.append(Self.count(file.embeddedSignatureCount, "podpis v PDF", "podpisy v PDF", "podpisov v PDF"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Reading signatures

    private static func pdfScan(_ data: Data) -> PDFSignatureScan {
        PDFSignatureScan(pdf: data)
    }

    private static func padesSignatures(_ scan: PDFSignatureScan, file: String, embedded: Bool) -> [Signature] {
        scan.signatures.map { entry in
            var signature = entry.cms.map { signature(cms: $0, format: .pades) } ?? Signature()
            let etsi = entry.subFilter?.hasPrefix("ETSI.") ?? true
            signature.format = etsi ? .pades : .pkcs7
            signature.level = etsi ? scan.level(of: entry) : nil
            signature.claimedSigningTime = signature.claimedSigningTime ?? entry.claimedTime
            signature.covers = [file]
            signature.embeddedIn = embedded ? file : nil
            return signature
        }
    }

    private static func signature(cms: CMSSignatureSummary, format: Signature.Format) -> Signature {
        var signature = Signature()
        if let certificate = cms.signerCertificate {
            apply(certificate: certificate, to: &signature)
        }
        signature.claimedSigningTime = cms.claimedSigningTime
        signature.timestamp = cms.timestamp
        signature.format = format
        return signature
    }

    private static func apply(certificate: Data, to signature: inout Signature) {
        signature.signer = CertificateNames.subjectSummary(certificate)
        signature.organization = CertificateNames.subjectOrganization(certificate)
            .flatMap { $0 == signature.signer ? nil : $0 }
        signature.issuer = CertificateNames.issuer(certificate)
        signature.isMandate = signature.signer.map { MandateCertificate.matches(subject: $0) } ?? false
    }

    private static func cadesLevel(_ cms: CMSSignatureSummary) -> String {
        if cms.hasArchiveTimestamp { return "LTA" }
        if cms.timestamp != nil { return cms.hasValidationData ? "LT" : "T" }
        return "B"
    }

    private static func applyManifest(_ xml: Data, indices: [String: [Int]], to signatures: inout [Signature]) {
        guard let document = try? XMLDocument(data: xml, options: [.nodeLoadExternalEntitiesNever]),
              let root = document.rootElement() else { return }
        let children = (root.children ?? []).compactMap { $0 as? XMLElement }
        // Duplicate SigReferences count once per manifest. Keep every DataObjectReference in order.
        var matches = Set<Int>()
        for child in children where child.localName == "SigReference" {
            if let name = child.attribute(forName: "URI")?.stringValue, let targets = indices[name] {
                matches.formUnion(targets)
            }
        }
        guard !matches.isEmpty else { return }
        let files = children.filter { $0.localName == "DataObjectReference" }
            .compactMap { $0.attribute(forName: "URI")?.stringValue }
            .map { $0.removingPercentEncoding ?? $0 }
        for index in matches { signatures[index].covers.append(contentsOf: files) }
    }

    /// One signature per `ds:Signature` in a signatures file; the whole file as one when it
    /// names none.
    private static func xadesSignatures(xml: Data) -> [Signature] {
        guard let root = (try? XMLDocument(data: xml, options: [.nodeLoadExternalEntitiesNever]))?.rootElement() else {
            return [xadesSignature(root: nil)]
        }
        var found: [XMLElement] = []
        func collect(_ element: XMLElement) {
            if element.localName == "Signature", element.uri == "http://www.w3.org/2000/09/xmldsig#" {
                found.append(element)
                return
            }
            for child in element.children ?? [] {
                if let child = child as? XMLElement { collect(child) }
            }
        }
        collect(root)
        return found.isEmpty ? [xadesSignature(root: root)] : found.map { xadesSignature(root: $0) }
    }

    private static func xadesSignature(root: XMLElement?) -> Signature {
        var certificate: Data?
        var signature = Signature(format: .xades)
        var timestampToken: Data?
        var timestamped = false
        var validationData = false
        var archived = false
        func walk(_ element: XMLElement) {
            switch element.localName {
            case "X509Certificate" where certificate == nil:
                certificate = Data(base64Encoded: element.stringValue ?? "", options: .ignoreUnknownCharacters)
            case "SigningTime" where signature.claimedSigningTime == nil:
                signature.claimedSigningTime = (element.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines))
                    .flatMap(Self.xmlDate)
            case "SignatureTimeStamp":
                timestamped = true
            case "EncapsulatedTimeStamp" where timestampToken == nil && element.parent?.localName == "SignatureTimeStamp":
                timestampToken = Data(base64Encoded: element.stringValue ?? "", options: .ignoreUnknownCharacters)
            case "CertificateValues", "RevocationValues", "TimeStampValidationData":
                validationData = true
            case "ArchiveTimeStamp":
                archived = true
            case "Reference":
                if let uri = element.attribute(forName: "URI")?.stringValue, !uri.isEmpty, !uri.hasPrefix("#") {
                    signature.covers.append(uri.removingPercentEncoding ?? uri)
                }
            default:
                break
            }
            for child in element.children ?? [] {
                if let child = child as? XMLElement { walk(child) }
            }
        }
        if let root { walk(root) }
        if let certificate { apply(certificate: certificate, to: &signature) }
        if timestamped {
            signature.timestamp = timestampToken.flatMap(CMSSignatureSummary.timestampToken)
                ?? CMSSignatureSummary.Timestamp(time: nil, authority: nil)
        }
        signature.level = archived ? "LTA" : timestamped ? (validationData ? "LT" : "T") : "B"
        return signature
    }

    private static func xmlDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    // MARK: - Text

    /// Slovak count with the right plural: 1 súbor, 2 súbory, 5 súborov.
    static func count(_ value: Int, _ one: String, _ few: String, _ many: String) -> String {
        "\(value) \(value == 1 ? one : (2...4).contains(value) ? few : many)"
    }

    /// Initials of the person in a certificate name, skipping roles ("MANDATÁR"), titles
    /// ("JUDr.") and numbers.
    static func initials(_ name: String?) -> String? {
        guard let name else { return nil }
        let words = name.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init).filter { word in
            guard let first = word.first, first.isLetter, !word.contains("."),
                  !word.contains(where: \.isNumber) else { return false }
            return !(word.count > 1 && word == word.uppercased())
        }
        guard let first = words.first?.first else { return nil }
        let last = words.count > 1 ? words.last?.first : nil
        return String([first, last].compactMap { $0 }).uppercased()
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen: [String] = []
        for value in values where !seen.contains(value) { seen.append(value) }
        return seen
    }

    static var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "sk_SK")
        formatter.timeZone = TimeZone(identifier: "Europe/Bratislava")
        formatter.dateFormat = "d. M. yyyy HH:mm"
        return formatter
    }
}

extension ContainerPreview.Signature {
    init(format: Format) {
        self.init()
        self.format = format
    }
}
