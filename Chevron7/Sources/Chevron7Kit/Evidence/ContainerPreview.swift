// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Foundation
import PDFKit
import Security

/// What Finder's Quick Look shows for an ASiC-E container: the files, what each signature says
/// about itself and the PDFs inside. Read from the container's structure alone: nothing here
/// checks a certificate, a digest or a timestamp, and the summary says so, because an extension
/// cannot reach the trust lists and a preview must never look like a validation.
public struct ContainerPreview: Sendable, Equatable {
    public struct File: Sendable, Equatable {
        public let name: String
        public let size: Int
    }

    public struct Signature: Sendable, Equatable {
        /// The subject of the first certificate in the signature, as written there, unchecked.
        public let signer: String?
        /// The signing time the signature claims for itself.
        public let claimedSigningTime: Date?
        public let hasSignatureTimestamp: Bool
        /// Documents the signature references, by name.
        public let covers: [String]
    }

    public let files: [File]
    public let signatures: [Signature]
    /// CAdES signatures (`META-INF/*.p7s`): counted, not read, so the preview never says
    /// "Bez podpisu" about a signed container.
    public let cadesSignatureCount: Int
    public let pdfs: [(name: String, data: Data)]

    public static func == (lhs: ContainerPreview, rhs: ContainerPreview) -> Bool {
        lhs.files == rhs.files && lhs.signatures == rhs.signatures && lhs.cadesSignatureCount == rhs.cadesSignatureCount
            && lhs.pdfs.map(\.name) == rhs.pdfs.map(\.name) && lhs.pdfs.map(\.data) == rhs.pdfs.map(\.data)
    }

    public init?(container: Data) {
        guard let entries = ASiCEContainerVerifier.readEntries(container),
              entries.contains(where: { $0.name == "mimetype" || $0.name.hasPrefix("META-INF/") }) else { return nil }
        let documents = entries.filter { $0.name != "mimetype" && !$0.name.hasPrefix("META-INF/") && !$0.name.hasSuffix("/") }
        files = documents.map { File(name: $0.name, size: $0.data.count) }
        pdfs = documents.filter { $0.data.starts(with: Data("%PDF-".utf8)) }.map { ($0.name, $0.data) }
        signatures = entries
            .filter { $0.name.hasPrefix("META-INF/") && $0.name.lowercased().contains("signatures")
                && $0.name.lowercased().hasSuffix(".xml") }
            .sorted { $0.name < $1.name }
            .map { Self.signature(xml: String(decoding: $0.data, as: UTF8.self)) }
        cadesSignatureCount = entries.filter {
            $0.name.hasPrefix("META-INF/") && $0.name.lowercased().hasSuffix(".p7s")
        }.count
    }

    /// The most pages of the inner PDFs a preview shows; Quick Look must answer quickly,
    /// and a scanned file can have hundreds.
    public static let maximumPreviewPages = 30

    // MARK: - Rendering

    /// One summary page followed by the pages of the PDFs inside, at most
    /// `maximumPreviewPages`; the summary says when pages were left out.
    public func renderedPDF(containerName: String) -> Data {
        let documents = pdfs.compactMap { PDFDocument(data: $0.data) }.filter { !$0.isLocked }
        let total = documents.reduce(0) { $0 + $1.pageCount }
        let shown = min(total, Self.maximumPreviewPages)
        let summary = summaryPage(containerName: containerName, pages: (shown: shown, total: total))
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

    /// The Slovak text of the summary page, kept apart from drawing so it can be tested.
    public func summaryLines(containerName: String, pages: (shown: Int, total: Int)? = nil) -> [String] {
        var lines = ["Kontajner ASiC-E: \(containerName)", ""]
        lines.append(files.count == 1 ? "1 súbor" : "Súbory: \(files.count)")
        for file in files {
            lines.append("  \(file.name) (\(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)))")
        }
        lines.append("")
        let signatureCount = signatures.count + cadesSignatureCount
        lines.append(signatureCount == 0 ? "Bez podpisu" : "Podpisy: \(signatureCount)")
        for signature in signatures {
            var parts = [signature.signer ?? "Podpisujúci neuvedený"]
            if let time = signature.claimedSigningTime { parts.append(Self.dateFormatter.string(from: time)) }
            parts.append(signature.hasSignatureTimestamp ? "s časovou pečiatkou" : "bez časovej pečiatky")
            lines.append("  " + parts.joined(separator: " · "))
            if !signature.covers.isEmpty {
                lines.append("    Pokrýva: " + signature.covers.joined(separator: ", "))
            }
        }
        if cadesSignatureCount > 0 {
            lines.append("  CAdES: \(cadesSignatureCount), podrobnosti ukáže Chevron7")
        }
        if let pages, pages.shown < pages.total {
            lines.append("")
            lines.append("Náhľad ukazuje prvých \(pages.shown) strán z \(pages.total).")
        }
        lines.append("")
        lines.append("Neoverené. Údaje sú prečítané z kontajnera bez overenia certifikátov, pečiatok a zmien.")
        lines.append("Podpisy overíte otvorením kontajnera v Chevron7.")
        return lines
    }

    private func summaryPage(containerName: String, pages: (shown: Int, total: Int)? = nil) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let data = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let lines = summaryLines(containerName: containerName, pages: pages)
        let text = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let font: NSFont = index == 0 ? .boldSystemFont(ofSize: 16)
                : line.hasPrefix("Neoverené") ? .boldSystemFont(ofSize: 11) : .systemFont(ofSize: 11)
            let color: NSColor = line.hasPrefix("Neoverené") ? .systemOrange : .black
            text.append(NSAttributedString(string: line + "\n", attributes: [.font: font, .foregroundColor: color]))
        }
        text.draw(with: page.insetBy(dx: 48, dy: 56), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.current = previous
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    // MARK: - Reading a signature

    private static func signature(xml: String) -> Signature {
        let document = try? XMLDocument(xmlString: xml, options: [.nodeLoadExternalEntitiesNever])
        var certificate: Data?
        var signingTime: Date?
        var timestamped = false
        var covers: [String] = []
        func walk(_ element: XMLElement) {
            switch element.localName {
            case "X509Certificate" where certificate == nil:
                certificate = Data(base64Encoded: element.stringValue ?? "", options: .ignoreUnknownCharacters)
            case "SigningTime" where signingTime == nil:
                signingTime = (element.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines))
                    .flatMap { ISO8601DateFormatter().date(from: $0) }
            case "SignatureTimeStamp":
                timestamped = true
            case "Reference":
                if let uri = element.attribute(forName: "URI")?.stringValue, !uri.isEmpty, !uri.hasPrefix("#") {
                    covers.append(uri.removingPercentEncoding ?? uri)
                }
            default:
                break
            }
            for child in element.children ?? [] {
                if let child = child as? XMLElement { walk(child) }
            }
        }
        if let root = document?.rootElement() { walk(root) }
        let signer = certificate
            .flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            .flatMap { SecCertificateCopySubjectSummary($0) as String? }
        return Signature(signer: signer, claimedSigningTime: signingTime,
                         hasSignatureTimestamp: timestamped, covers: covers)
    }

    private static var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "sk_SK")
        formatter.timeZone = TimeZone(identifier: "Europe/Bratislava")
        formatter.dateFormat = "d. M. yyyy HH:mm"
        return formatter
    }
}
